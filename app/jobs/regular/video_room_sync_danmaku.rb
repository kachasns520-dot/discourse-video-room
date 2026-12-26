# frozen_string_literal: true

module ::Jobs
  class VideoRoomSyncDanmaku < ::Jobs::Base
    sidekiq_options retry: 0, queue: "low"
    LOCK_TTL = 10.minutes.to_i

    def execute(args)
      subscription = ::VideoRoom::DanmakuSyncSubscription.find_by(id: args["subscription_id"])
      return if subscription.nil? || !subscription.enabled?
      key = "video-room:danmaku-sync:#{subscription.id}"
      return unless Discourse.redis.set(key, "1", nx: true, ex: LOCK_TTL)
      run =
        ::VideoRoom::DanmakuSyncRun.create!(
          subscription_id: subscription.id,
          status: "running",
          started_at: Time.zone.now,
        )
      begin
        topic = ::Topic.find_by(id: subscription.topic_id)
        episode = topic && ::VideoRoom::VideoBounds.episode_for(topic, subscription.video_index)
        target_missing =
          topic.nil? || !::VideoRoom::VideoBounds.valid_index?(topic, subscription.video_index) ||
            (subscription.episode_id.present? && episode.nil?)
        if target_missing
          subscription.update_columns(
            enabled: false,
            disabled_reason: "video_changed",
            next_sync_at: nil,
            updated_at: Time.zone.now,
          )
          run.update_columns(status: "skipped", finished_at: Time.zone.now)
          return
        end

        # 目标集只决定弹幕写到哪里；拉取来源始终是订阅里的 BV，和
        # 目标集是 YouTube、本地文件还是 B 站无关。
        data = ::VideoRoom::BilibiliDanmaku.fetch(subscription.bvid, page: subscription.page)
        import =
          ::VideoRoom::DanmakuImporter.call(
            topic:,
            video_index: subscription.video_index,
            bvid: subscription.bvid,
            page: subscription.page,
            offset_ms: subscription.offset_ms,
            user: ::Discourse.system_user,
            data:,
          )
        run.update_columns(
          status: "done",
          fetched_count: import.fetched,
          inserted_count: import.inserted,
          duplicate_count: [import.fetched - import.inserted, 0].max,
          finished_at: Time.zone.now,
        )
        subscription.schedule_next!(new_count: import.inserted, empty: import.inserted.zero?)
        publish_summary(subscription, import.inserted)
      rescue ::VideoRoom::BilibiliDanmaku::FetchError => e
        run.update_columns(
          status: "failed",
          http_status: e.http_status,
          error_class: e.class.name,
          error_message: e.message,
          finished_at: Time.zone.now,
        )
        subscription.schedule_next!(
          new_count: 0,
          empty: true,
          error: e.message,
          http_status: e.http_status,
        )
      rescue StandardError => e
        run.update_columns(
          status: "failed",
          error_class: e.class.name,
          error_message: e.message,
          finished_at: Time.zone.now,
        )
        subscription.schedule_next!(new_count: 0, empty: true, error: e.message)
      ensure
        Discourse.redis.del(key)
      end
    end

    private

    def publish_summary(subscription, count)
      return if count <= 0
      ::MessageBus.publish(
        "/video-room/danmaku-sync/#{subscription.topic_id}/#{subscription.video_index}",
        {
          type: "danmaku_sync",
          topic_id: subscription.topic_id,
          video_index: subscription.video_index,
          new_count: count,
          at: Time.zone.now.iso8601,
        },
      )
    rescue StandardError => e
      Rails.logger.warn("[video-room] sync summary failed: #{e.class}: #{e.message}")
    end
  end
end
