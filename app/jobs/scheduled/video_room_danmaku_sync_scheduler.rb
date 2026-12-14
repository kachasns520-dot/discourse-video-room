# frozen_string_literal: true

module ::Jobs
  class VideoRoomDanmakuSyncScheduler < ::Jobs::Scheduled
    every 1.minute

    def execute(_args)
      now = Time.zone.now
      ::VideoRoom::DanmakuSyncSubscription.enabled
        .where("next_sync_at IS NULL OR next_sync_at <= ?", now)
        .order(:next_sync_at).limit(::VideoRoom::DanmakuSyncSubscription::MAX_BATCH).to_a.each do |subscription|
          jitter = rand(0..30)
          subscription.update_columns(next_sync_at: now + jitter.seconds + 5.minutes, updated_at: now)
          ::Jobs.enqueue_in(jitter.seconds, :video_room_sync_danmaku, subscription_id: subscription.id)
        end
    end
  end
end
