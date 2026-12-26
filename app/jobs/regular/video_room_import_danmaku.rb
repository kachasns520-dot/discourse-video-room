# frozen_string_literal: true

module ::Jobs
  class VideoRoomImportDanmaku < ::Jobs::Base
    sidekiq_options retry: 0, queue: "low"

    def execute(args)
      token = args["token"].to_s
      status = ::VideoRoom::DanmakuImportStatus
      topic = ::Topic.find_by(id: args["topic_id"])
      user = ::User.find_by(id: args["user_id"])
      if token.blank? || topic.nil? || user.nil? || !user.staff?
        status.failed(token, "invalid")
        return
      end
      video_index = args["video_index"].to_i
      page = args["page"].to_i
      bvid = args["bvid"].to_s.strip
      unless bvid.match?(/\ABV[0-9A-Za-z]{9,11}\z/) && page >= 1 &&
               ::VideoRoom::VideoBounds.valid_index?(topic, video_index)
        status.failed(token, "invalid_params")
        return
      end
      result =
        begin
          ::VideoRoom::BilibiliDanmaku.fetch(bvid, page: page)
        rescue ::VideoRoom::BilibiliDanmaku::FetchError => error
          status.failed(token, "fetch_failed:#{error.http_status || "network"}")
          return
        end
      status.running(token, imported: 0)
      import =
        ::VideoRoom::DanmakuImporter.call(
          topic:,
          video_index:,
          bvid:,
          page:,
          offset_ms: args["offset_ms"].to_i,
          user:,
          data: result,
        )
      status.done(
        token,
        imported: import.inserted,
        skipped: [import.fetched - import.inserted, 0].max,
        total: ::VideoRoom::Danmaku.where(topic_id: topic.id, video_index:).count,
        cid: import.cid,
        part: import.part,
        duration: import.duration,
      )
    rescue StandardError => e
      Rails.logger.warn("[video-room] danmaku import failed: #{e.class}: #{e.message}")
      status.failed(token, "failed")
    end
  end
end
