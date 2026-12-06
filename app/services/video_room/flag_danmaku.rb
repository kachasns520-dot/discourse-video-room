# frozen_string_literal: true

module ::VideoRoom
  # 举报一条弹幕。走官方审核队列（Reviewable），不自己造一张举报表：
  # 这样举报会出现在 /review 里，员工用熟悉的那套界面处理。
  #
  # 两道防线：
  #   1. 查找带 topic_id / video_index，只能在弹幕所属的那个范围里举报；
  #   2. 门槛与限流：信任等级不够、或同一人短时间内举报过多，都不再受理，
  #      免得一个人把审核队列刷满。
  class FlagDanmaku
    include Service::Base

    MAX_FLAGS_PER_HOUR = 20

    params do
      attribute :danmaku_id, :integer
      attribute :topic_id, :integer
      attribute :video_index, :integer
      attribute :reason, :string
      validates :danmaku_id, presence: true
      validates :topic_id, presence: true
      validates :video_index, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
    end

    model :danmaku
    policy :not_own_danmaku
    policy :trust_level_ok
    policy :within_rate_limit

    step :flag

    private

    def fetch_danmaku(params:)
      Danmaku.alive.find_by(
        id: params.danmaku_id,
        topic_id: params.topic_id,
        video_index: params.video_index.to_i,
      )
    end

    def not_own_danmaku(guardian:, danmaku:)
      guardian.user.present? && danmaku.user_id != guardian.user.id
    end

    def trust_level_ok(guardian:)
      user = guardian.user
      return true if user.nil?
      return true if guardian.is_staff?
      return true if user.trust_level >= SiteSetting.video_room_danmaku_flag_min_trust_level

      false
    end

    def within_rate_limit(guardian:)
      user = guardian.user
      return true if user.nil?
      return true if guardian.is_staff?

      RateLimiter.new(user, "video_room_danmaku_flag", MAX_FLAGS_PER_HOUR, 1.hour).can_perform?
    rescue RateLimiter::LimitExceeded
      false
    end

    def flag(guardian:, danmaku:, params:)
      RateLimiter.new(
        guardian.user,
        "video_room_danmaku_flag",
        MAX_FLAGS_PER_HOUR,
        1.hour,
      ).performed!

      reviewable =
        ReviewableVideoRoomDanmaku.needs_review!(
          topic: danmaku.topic,
          created_by: guardian.user,
          target: danmaku,
          target_created_by: danmaku.user,
          reviewable_by_moderator: true,
          potential_spam: false,
          payload: {
            "danmaku_body" => danmaku.body,
            "reason" => params.reason.to_s,
          },
        )

      reviewable.add_score(
        guardian.user,
        ReviewableScore.types[:notify_moderators],
        reason: nil,
        force_review: true,
      )
    end
  end
end
