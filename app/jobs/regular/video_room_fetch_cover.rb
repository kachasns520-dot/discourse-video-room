# frozen_string_literal: true

module ::Jobs
  # 抓外站视频封面。
  #
  # 放在后台跑而不是烘焙帖子的过程里：抓图要发外部请求，
  # B 站还可能把人挡几秒，发帖不该等它。
  class VideoRoomFetchCover < ::Jobs::Base
    sidekiq_options retry: 2

    def execute(args)
      topic_id = args["topic_id"]
      return if topic_id.blank?

      meta = ::VideoRoom::TopicMeta.find_by(topic_id: topic_id)
      return if meta.nil?
      # 已经有封面（站内视频的 poster、或之前抓过）就不重抓
      return if meta.cover_url.present?
      return if meta.source_kind.blank? || meta.source_kind == "file"

      ::VideoRoom::CoverFetcher.fetch!(meta)
    end
  end
end
