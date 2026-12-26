# frozen_string_literal: true

module ::VideoRoom
  class DanmakuSyncSubscription < ActiveRecord::Base
    self.table_name = "video_room_danmaku_sync_subscriptions"

    BVID_PATTERN = /\ABV[0-9A-Za-z]{9,11}\z/
    EMPTY_BACKOFF = [5.minutes, 15.minutes, 1.hour, 3.hours, 6.hours, 12.hours, 24.hours].freeze
    ERROR_BACKOFF = [5.minutes, 15.minutes, 1.hour, 6.hours].freeze
    EMPTY_STOP_AFTER = 8
    ERROR_STOP_AFTER = 5
    MAX_ENABLED_DAYS = 30
    MAX_BATCH = 20

    belongs_to :topic
    validates :topic_id, :video_index, :bvid, :page, presence: true
    validates :bvid, format: { with: BVID_PATTERN }
    validates :page, numericality: { only_integer: true, greater_than_or_equal_to: 1 }
    validates :video_index, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
    validates :offset_ms, numericality: { only_integer: true }

    scope :enabled, -> { where(enabled: true) }
    scope :due,
          ->(now = Time.zone.now) do
            enabled.where("next_sync_at IS NULL OR next_sync_at <= ?", now)
          end

    # 目标集可以来自任何平台；订阅只记录弹幕源。重烘焙后只要目标集还在，
    # 就不因为 URL、平台或封面变化停用。只有整集被删掉才解绑。
    def self.reconcile_topic!(topic)
      return if topic.nil?

      now = Time.zone.now
      has_episodes = ::VideoRoom::Episode.where(topic_id: topic.id).exists?
      where(topic_id: topic.id).find_each do |subscription|
        episode = ::VideoRoom::VideoBounds.episode_for(topic, subscription.video_index)
        # 没有分集的旧帖允许第 0 集；但如果订阅原本绑定过一个真实分集，
        # 该分集被删掉后不能继续把这个 0 当成合法目标。
        valid = ::VideoRoom::VideoBounds.valid_index?(topic, subscription.video_index)
        valid = false if valid && subscription.episode_id.present? && episode.nil?
        target_invalid = !valid || (!has_episodes && !subscription.video_index.zero?)
        if target_invalid
          subscription.update_columns(
            enabled: false,
            disabled_reason: "video_changed",
            next_sync_at: nil,
            updated_at: now,
          )
          next
        end
        attrs = { updated_at: now }
        attrs[:episode_id] = episode&.id if subscription.episode_id != episode&.id

        # 旧代码曾把非 B 站目标或换 URL 的订阅标成 video_changed。
        # 目标现在仍然存在，就把这类误停用恢复；其它停用原因保持原样。
        if subscription.disabled_reason == "video_changed"
          attrs[:enabled] = true
          attrs[:disabled_reason] = nil
          attrs[:next_sync_at] = now
        end

        subscription.update_columns(attrs) if attrs.length > 1
      end
    end

    def self.reconcile_all!
      distinct
        .pluck(:topic_id)
        .each do |topic_id|
          topic = ::Topic.find_by(id: topic_id)
          reconcile_topic!(topic) if topic
        end
    end

    # 前端读弹幕时按当前订阅的 B 站来源过滤，而不是按目标视频的 video_id 过滤。
    # 这样 YouTube、本地视频和 m3u8 目标也能读到导入的 B 站弹幕。
    def self.source_bvid_for(topic_id, video_index)
      where(topic_id:, video_index:).order(enabled: :desc, id: :desc).pick(:bvid)
    end

    def schedule_next!(new_count:, empty:, error: nil, http_status: nil)
      now = Time.zone.now
      attrs = { last_attempt_at: now, updated_at: now }
      if error
        attrs[:last_error] = error.to_s
        attrs[:last_http_status] = http_status
        attrs[:error_count] = error_count + 1
        if error_count + 1 >= ERROR_STOP_AFTER || http_status == 404
          attrs[:enabled] = false
          attrs[:next_sync_at] = nil
          attrs[:disabled_reason] = http_status == 404 ? "video_not_found" : "sync_error"
        else
          attrs[:next_sync_at] = now + ERROR_BACKOFF[[error_count, ERROR_BACKOFF.size - 1].min]
        end
      else
        attrs[:last_synced_at] = now
        attrs[:last_error] = nil
        attrs[:last_http_status] = nil
        attrs[:error_count] = 0
        attrs[:last_new_count] = new_count
        if new_count.positive?
          attrs[:consecutive_empty_runs] = 0
          attrs[:next_sync_at] = now + EMPTY_BACKOFF.first
        else
          next_empty = consecutive_empty_runs + 1
          attrs[:consecutive_empty_runs] = next_empty
          if next_empty >= EMPTY_STOP_AFTER
            attrs[:enabled] = false
            attrs[:next_sync_at] = nil
            attrs[:disabled_reason] = "no_new_danmaku"
          else
            attrs[:next_sync_at] = now + EMPTY_BACKOFF[[next_empty - 1, EMPTY_BACKOFF.size - 1].min]
          end
        end
      end

      if attrs[:enabled] != false && now - created_at > MAX_ENABLED_DAYS.days
        attrs[:enabled] = false
        attrs[:next_sync_at] = nil
        attrs[:disabled_reason] = "expired"
      end
      update_columns(attrs)
    end
  end
end

# == Schema Information
#
# Table name: video_room_danmaku_sync_subscriptions
#
#  id                     :bigint           not null, primary key
#  bvid                   :string           not null
#  consecutive_empty_runs :integer          default(0), not null
#  disabled_reason        :string
#  enabled                :boolean          default(FALSE), not null
#  error_count            :integer          default(0), not null
#  last_attempt_at        :datetime
#  last_error             :string
#  last_http_status       :integer
#  last_new_count         :integer          default(0), not null
#  last_synced_at         :datetime
#  lock_version           :integer          default(0), not null
#  next_sync_at           :datetime
#  offset_ms              :integer          default(0), not null
#  page                   :integer          default(1), not null
#  video_index            :integer          default(0), not null
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#  created_by_id          :integer
#  episode_id             :bigint
#  topic_id               :integer          not null
#
# Indexes
#
#  idx_vr_danmaku_sync_due       (enabled,next_sync_at)
#  idx_vr_danmaku_sync_identity  (topic_id,bvid,page) UNIQUE
#  idx_vr_danmaku_sync_target    (topic_id,video_index) UNIQUE
#
