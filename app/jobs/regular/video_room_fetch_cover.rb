# frozen_string_literal: true

module ::Jobs
  # 抓外站视频封面。
  #
  # 放在后台跑而不是烘焙帖子的过程里：抓图要发外部请求，
  # B 站还可能把人挡几秒，发帖不该等它。
  #
  # 一份合集里每一集可能来自不同平台、不同视频号，封面各不相同，
  # 所以按「缺封面的那一集」逐集抓，抓到的写回那一集；
  # 顺带补上整帖的 TopicMeta（列表卡片用）。
  class VideoRoomFetchCover < ::Jobs::Base
    sidekiq_options retry: 2

    # 一次任务最多抓这么多集：合集可能有三十几集，
    # 一次全抓会把外站请求打满，也拖长队列。
    MAX_PER_RUN = 8

    def execute(args)
      topic_id = args["topic_id"]
      return if topic_id.blank?

      episodes = ::VideoRoom::Episode.where(topic_id: topic_id).order(:position).to_a
      missing = episodes.select(&:cover_missing?).first(MAX_PER_RUN)

      missing.each do |episode|
        cover = ::VideoRoom::CoverFetcher.fetch_for_video!(
          kind: episode.kind,
          video_id: episode.video_id,
        )
        next if cover.blank?

        ::VideoRoom::EpisodeSync.apply_cover!(
          topic_id: topic_id,
          video_id: episode.video_id,
          cover_url: cover,
        )
      end

      sync_topic_meta(topic_id)
    end

    private

    def sync_topic_meta(topic_id)
      meta = ::VideoRoom::TopicMeta.find_by(topic_id: topic_id)
      return if meta.nil?
      return if meta.cover_url.present?
      return if meta.source_kind.blank? || meta.source_kind == "file"

      ::VideoRoom::CoverFetcher.fetch!(meta)
    end
  end
end