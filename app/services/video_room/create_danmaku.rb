# frozen_string_literal: true

module ::VideoRoom
  # 创建一条弹幕。权限判定全部走 VideoRoom::Permissions，
  # 控制器与这里用同一套规则，避免按钮亮着却发不出去。
  #
  # 内容审核走核心现成的 WordWatcher，和帖子回复同一套规则：
  #   · 命中「屏蔽」词（block）→ 直接拒绝，不入库
  #   · 命中「需要审核」词（require_approval）→ 存成待审，不进公开列表
  #   · 命中「替换」词（censor / replace）→ 落库前替换成 ***
  class CreateDanmaku
    include Service::Base

    params do
      attribute :topic_id, :integer
      attribute :video_index, :integer
      attribute :body, :string
      attribute :at_ms, :integer
      attribute :style, :string
      attribute :color, :string

      validates :topic_id, presence: true
      # 上限读站点设置（video_room_danmaku_max_length）：
      # 后台把上限改成 10 的时候，输入 50 个字必须发不出去。
      validates :body, presence: true, length: { maximum: Danmaku::SIZE_LIMIT }
      validate :body_within_site_limit
      validates :at_ms, numericality: { greater_than_or_equal_to: 0 }
      # 集数必须是非负整数。之前没校验：传 -5 会在 save! 抛异常变成 500，
      # 传 999999 会写进一条永远读不出来的孤儿弹幕。
      validates :video_index, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

      def body_within_site_limit
        limit = SiteSetting.video_room_danmaku_max_length.to_i
        return if limit <= 0
        return if body.to_s.length <= limit

        errors.add(:body, :too_long, count: limit)
      end
    end

    model :topic
    policy :can_send
    policy :valid_video_index
    policy :at_ms_in_bounds
    policy :within_video_capacity
    policy :within_daily_capacity
    step :check_watched_words
    model :danmaku, :instantiate_danmaku

    step :persist

    private

    def fetch_topic(params:)
      Topic.find_by(id: params.topic_id)
    end

    def can_send(guardian:, topic:)
      Permissions.can_send?(guardian: guardian, topic: topic)
    end

    def valid_video_index(params:, topic:)
      VideoBounds.valid_index?(topic, params.video_index.to_i)
    end

    def at_ms_in_bounds(params:, topic:)
      at_ms = params.at_ms.to_i
      at_ms >= 0 && at_ms <= VideoBounds.max_at_ms(topic, params.video_index.to_i)
    end

    # 单集总数上限（含已删除的行：它们仍占唯一索引，算进来才不会无限增长后再撞库）。
    def within_video_capacity(params:, topic:)
      limit = SiteSetting.video_room_danmaku_max_per_video.to_i
      return true if limit <= 0

      Danmaku.where(topic_id: topic.id, video_index: params.video_index.to_i).count < limit
    end

    # 同一用户 24 小时内在同一集的手动发送上限；导入（source_kind=bilibili）不计入。
    def within_daily_capacity(params:, guardian:, topic:)
      limit = SiteSetting.video_room_danmaku_daily_limit.to_i
      user = guardian.user
      return true if limit <= 0 || user.nil?

      Danmaku
        .alive
        .where(
          topic_id: topic.id,
          video_index: params.video_index.to_i,
          user_id: user.id,
          source_kind: nil,
        )
        .where("created_at > ?", 1.day.ago)
        .count < limit
    end

    # 屏蔽词直接拦在这里；需要审核的记下来，后面存成待审。
    # 注意：step 只把 keyreq 参数切进来，context 是服务的属性，直接读。
    def check_watched_words(params:)
      watcher = WordWatcher.new(params.body.to_s)
      context[:needs_approval] = watcher.requires_approval?

      fail!("blocked word") if watcher.should_block?
    end

    def instantiate_danmaku(params:, guardian:, topic:)
      Danmaku.new(
        topic_id: topic.id,
        video_index: params.video_index.to_i,
        user_id: guardian.user.id,
        # 命中的替换词在落库前就换掉，原始内容不入库
        body: WordWatcher.apply_to_text(params.body.to_s.strip),
        at_ms: params.at_ms.to_i,
        style: Danmaku.normalize_style(params.style),
        pending_review: !!context[:needs_approval],
        color:
          Danmaku.normalize_color(params.color, allow_color: Permissions.can_use_color?(guardian)),
      )
    end

    def persist(danmaku:)
      Danmaku.transaction do
        danmaku.save!

        # 待审的那批不推、也不进公开列表，但要进官方的 /review 队列，
        # 否则员工既看不到也没法放行，等于静默吞掉。
        # 和落库在同一个事务里：审核项建不起来时弹幕一起回滚，
        # 不会留下一条 pending_review 却没有任何审核项的“幽灵弹幕”。
        create_reviewable(danmaku) if danmaku.pending_review
      end

      self.class.publish_public(danmaku) unless danmaku.pending_review
    end

    def create_reviewable(danmaku)
      reviewable =
        ReviewableVideoRoomDanmaku.needs_review!(
          topic: danmaku.topic,
          created_by: Discourse.system_user,
          target: danmaku,
          target_created_by: danmaku.user,
          reviewable_by_moderator: true,
          potential_spam: false,
          payload: {
            "danmaku_body" => danmaku.body,
            "reason" => "watched_word_requires_approval",
          },
        )
      reviewable.add_score(
        Discourse.system_user,
        ReviewableScore.types[:needs_approval],
        reason: nil,
        force_review: true,
      )
      reviewable
    end

    # 审核放行之后要把这条推给在线的人，和刚发出去时同一路。
    #
    # 广播范围照核心 Topic#secure_audience_publish_messages：公开话题返回空（谁都能收），
    # 读受限分类返回那几条 group_ids，私信返回允许的用户。
    # 不能再写死 group_ids: [everyone]：everyone 是组 id 0，普通用户的
    # belonging_to_group_ids 里根本没有 0，于是两种站都不对：
    #   · 开了 granular_anonymous_and_logged_in_groups_permissions 的站，只剩管理员收得到；
    #   · 没开的站靠追加的 everyone 伪组，所有登录用户都收得到 —— 包括本来看不到那个
    #     私密分类的人。
    def self.publish_public(danmaku)
      audience = audience_for(danmaku.topic)
      return if audience.nil?

      MessageBus.publish(
        channel(danmaku.topic_id, danmaku.video_index),
        danmaku.as_public_json,
        audience,
      )
    end

    # 返回给 MessageBus 的权限参数：{} 表示不限，nil 表示谁都读不到（这条干脆不推）。
    #
    # 不能用 compact_blank：它会把空数组一起删掉，而「读受限但名单为空」恰恰是
    # 谁都不该收到的信号，删掉就变成不限制；MessageBus 自己也拒绝空数组
    # （InvalidMessageTarget），所以两种情况只能自己先判。
    def self.audience_for(topic)
      return {} if topic.nil?

      audience = topic.secure_audience_publish_messages || {}
      return nil if audience.values.any? { |value| value.is_a?(Array) && value.empty? }

      audience.compact
    end

    def self.channel(topic_id, video_index)
      "/video-room/danmaku/#{topic_id}/#{video_index}"
    end
  end
end
