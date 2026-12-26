# frozen_string_literal: true

module ::VideoRoom
  # 弹幕的读写接口：读一集、发一条、删一条、举报一条。
  #
  # 限流放 controller（入口策略），权限判定放 VideoRoom::Permissions（业务规则），
  # 两边都用同一份规则，避免出现「按钮亮着却发不出去」。
  class DanmakuController < ::ApplicationController
    requires_plugin VideoRoom::PLUGIN_NAME

    MAX_LIST = 2_000

    before_action :ensure_plugin_enabled
    before_action :find_topic
    before_action :check_topic_visible
    before_action :ensure_logged_in, only: %i[create destroy flag]
    before_action :rate_limit!, only: :create

    def index
      render json: {
               danmaku: serialize_list,
               mine: serialize_mine,
               buckets: bucket_counts,
               snapshot_id: snapshot_id,
               next_cursor: @next_cursor,
               can_send: can_send?,
               can_color: Permissions.can_use_color?(guardian),
               max_length: SiteSetting.video_room_danmaku_max_length,
               colors: Danmaku::COLORS,
               free_color: Danmaku::FREE_COLOR,
               undo_window_seconds: Danmaku::UNDO_WINDOW_SECONDS,
             }
    end

    def create
      CreateDanmaku.call(service_params) do |result|
        on_success { |danmaku:| render json: { danmaku: serialize(danmaku) }, status: :created }
        on_failed_contract do |contract|
          render_json_error(contract.errors.full_messages.join("，"), status: 422)
        end
        on_model_not_found(:topic) { raise Discourse::NotFound }
        on_failed_policy(:can_send) do
          render_json_error(I18n.t("video_room.errors.not_allowed"), status: 403)
        end
        on_failed_policy(:valid_video_index) do
          render_json_error(I18n.t("video_room.errors.bad_video"), status: 422)
        end
        on_failed_policy(:at_ms_in_bounds) do
          render_json_error(I18n.t("video_room.errors.at_ms_out_of_range"), status: 422)
        end
        on_failed_policy(:within_video_capacity) do
          render_json_error(I18n.t("video_room.errors.video_full"), status: 422)
        end
        on_failed_policy(:within_daily_capacity) do
          render_json_error(I18n.t("video_room.errors.daily_limit"), status: 429)
        end
        on_failed_step(:check_watched_words) do
          render_json_error(I18n.t("video_room.errors.blocked_word"), status: 422)
        end
        on_failure { render_json_error(I18n.t("video_room.errors.blank"), status: 422) }
      end
    end

    def destroy
      DeleteDanmaku.call(service_params) do |result|
        on_success { render json: success_json }
        on_model_not_found(:danmaku) { raise Discourse::NotFound }
        on_failed_policy(:can_delete) { raise Discourse::InvalidAccess }
        on_failure { render_json_error(I18n.t("video_room.errors.delete_failed")) }
      end
    end

    def flag
      FlagDanmaku.call(service_params) do |result|
        on_success { render json: success_json }
        on_model_not_found(:danmaku) { raise Discourse::NotFound }
        on_failed_policy(:not_own_danmaku) do
          render_json_error(I18n.t("video_room.errors.self_flag"))
        end
        on_failed_policy(:trust_level_ok) do
          render_json_error(I18n.t("video_room.errors.not_allowed_flag"), status: 403)
        end
        on_failed_policy(:within_rate_limit) do
          render_json_error(I18n.t("video_room.errors.too_many_flags"), status: 429)
        end
        on_failure { render_json_error(I18n.t("video_room.errors.flag_failed")) }
      end
    end

    private

    def ensure_plugin_enabled
      raise Discourse::NotFound unless SiteSetting.video_room_enabled
      raise Discourse::NotFound unless SiteSetting.video_room_danmaku_enabled
    end

    def find_topic
      @topic = Topic.find_by(id: params[:topic_id])
      raise Discourse::NotFound if @topic.nil?
    end

    def check_topic_visible
      raise Discourse::NotFound unless guardian.can_see?(@topic)
    end

    def video_index
      @video_index ||= (params[:video_index] || 0).to_i
    end

    # 同一用户每分钟最多发这么多条，用官方限流器，不自己数时间戳。
    def rate_limit!
      return if current_user.nil?

      RateLimiter.new(
        current_user,
        "video_room_danmaku_create",
        SiteSetting.video_room_danmaku_rate_limit,
        1.minute,
      ).performed!
    rescue RateLimiter::LimitExceeded
      render_json_error(I18n.t("video_room.errors.rate_limited"), status: 429)
    end

    def can_send?
      Permissions.can_send?(guardian: guardian, topic: @topic)
    end

    # 所有分页都固定到同一个 id 水位，实时新增不会改变打开中的列表。
    def snapshot_id
      @snapshot_id ||=
        if params[:snapshot_id].present?
          nonnegative_integer(:snapshot_id)
        else
          Danmaku.maximum(:id) || 0
        end
    end

    def clip_scope
      scope = Danmaku.for_clip(@topic.id, video_index)
      # 导入来源由订阅保存，不拿目标视频的 video_id 当来源。
      # 没有订阅时保留所有历史导入行；有订阅时只读当前这只 BV 的行，
      # 避免同一目标换 BV 后把两份来源混在一起。
      source_bvid = VideoRoom::DanmakuSyncSubscription.source_bvid_for(@topic.id, video_index)
      if source_bvid.present?
        scope = scope.where("source_kind IS NULL OR source_video_id = ?", source_bvid)
      end
      scope.where("id <= ?", snapshot_id)
    end

    def nonnegative_integer(name)
      value = Integer(params[name], exception: false)
      unless value && value >= 0 && value <= 9_223_372_036_854_775_807
        raise Discourse::InvalidParameters.new(name)
      end
      value
    end

    def bucket_counts
      return nil if params[:include_buckets] == "false"
      clip_scope
        .reorder(nil)
        .group("at_ms / 60000")
        .count
        .sort
        .map { |minute, count| { minute: minute, count: count } }
    end

    def serialize_list
      return [] if params[:metadata_only] == "true"
      scope = clip_scope
      if params[:from_ms].present? || params[:to_ms].present?
        from = params[:from_ms].present? ? nonnegative_integer(:from_ms) : 0
        to = params[:to_ms].present? ? nonnegative_integer(:to_ms) : 2_147_483_648
        raise Discourse::InvalidParameters.new(:to_ms) if to < from
        scope = scope.for_range(from, to)
      end
      if params[:after_id].present?
        at_ms = nonnegative_integer(:after_ms)
        id = nonnegative_integer(:after_id)
        scope = scope.where("(at_ms, id) > (?, ?)", at_ms, id)
      end
      limit = params[:limit].present? ? nonnegative_integer(:limit).clamp(1, MAX_LIST) : MAX_LIST
      rows = scope.reorder(:at_ms, :id).includes(:user).limit(limit + 1).to_a
      if rows.length > limit
        # 先切到 limit 再取游标：之前是 pop 完再读 rows.last，
        # limit=1 且这一页正好 2 条时 pop 完整页为空，rows.last 是 nil 直接 500。
        rows = rows.first(limit)
        @next_cursor = { at_ms: rows.last.at_ms, id: rows.last.id }
      end
      rows.map { |row| serialize(row) }
    end

    # 首屏/刷新时单独带回本人最近的弹幕。导入可能把前 2000 条占满，
    # 手动刚发的那条不一定在第一页；它仍然应该出现在画面上。
    def serialize_mine
      return [] if current_user.nil? || params[:metadata_only] == "true"

      clip_scope
        .where(user_id: current_user.id)
        .includes(:user)
        .reorder(id: :desc)
        .limit(MAX_LIST)
        .to_a
        .reverse
        .map { |row| serialize(row) }
    end

    def serialize(row)
      {
        id: row.id,
        body: row.body,
        at_ms: row.at_ms,
        style: row.style_name,
        color: row.color,
        username: row.user&.username,
        name: row.user&.name,
        avatar_template: row.user&.avatar_template,
        can_delete: Permissions.can_delete?(guardian: guardian, danmaku: row),
        is_mine: current_user.present? && row.user_id == current_user.id,
        created_at: row.created_at&.iso8601,
      }
    end

    # 路由里那一段叫 :id，service 要的是 danmaku_id；统一在这里补。
    def service_params
      super.deep_merge(
        params: {
          topic_id: @topic.id,
          video_index: video_index,
          danmaku_id: params[:id],
        },
      )
    end
  end
end
