# frozen_string_literal: true

module ::Jobs
  # 抓外站视频封面。
  #
  # 放在后台跑而不是烘焙帖子的过程里：抓图要发外部请求，
  # B 站还可能把人挡几秒，发帖不该等它。
  #
  # 一份合集里每一集可能来自不同平台、不同视频号，封面各不相同，
  # 所以按「缺封面的那一集」逐集抓，抓到的写回那一集。
  #
  # 分批是为了不把外站请求一次打满，但**必须自己续跑**：
  # 以前只抓前 8 条就结束，30 集的合集剩下的永远补不上，
  # 只能靠人手动跑一遍 —— 那不算自动。
  class VideoRoomFetchCover < ::Jobs::Base
    sidekiq_options retry: 2

    # 一批最多抓这么多集：合集可能有三十几集，
    # 一次全抓会把外站请求打满，也拖长队列。
    BATCH_SIZE = 8

    # 最多续跑几次（8 × 12 = 96 集）。防止某张图永远抓不到时无限排队。
    MAX_BATCHES = 12

    def execute(args)
      topic_id = args["topic_id"]
      return if topic_id.blank?

      batch = args["batch"].to_i

      episodes =
        ::VideoRoom::Episode.where(topic_id: topic_id).order(:position).to_a
      missing = episodes.select(&:cover_missing?).first(BATCH_SIZE)
      post = ::Post.find_by(topic_id: topic_id, post_number: 1)

      missing.each do |episode|
        cover =
          ::VideoRoom::CoverFetcher.fetch_for_video!(
            kind: episode.kind,
            video_id: episode.video_id,
            post: post,
          )
        next if cover.blank?

        ::VideoRoom::EpisodeSync.apply_cover!(
          topic_id: topic_id,
          video_id: episode.video_id,
          cover_url: cover,
        )
      end

      sync_topic_meta(topic_id)

      # 还有没抓到的就排下一批。
      #
      # 判据用「这一批有没有真的新增封面」而不是「还剩几条」：
      # 抓失败的那几条会一直留在 missing 里，只看剩余条数会无限排队。
      still_missing =
        ::VideoRoom::Episode.where(topic_id: topic_id).select(&:cover_missing?)
      return if still_missing.blank?
      return if batch + 1 >= MAX_BATCHES
      return if missing.empty?

      ::Jobs.enqueue(:video_room_fetch_cover, topic_id: topic_id, batch: batch + 1)
    end

    private

    def sync_topic_meta(topic_id)
      meta = ::VideoRoom::TopicMeta.find_by(topic_id: topic_id)
      return if meta.nil?
      return if meta.source_kind.blank? || meta.source_kind == "file"
      return if file_present?(meta.cover_url)

      # 帖子封面「地址在、文件没了」（孤儿上传被清理）同样算缺：
      # 先用本帖第一张还好的分集封面顶上，没有才重新抓。
      first = ::VideoRoom::Episode
        .where(topic_id: topic_id)
        .where.not(cover_url: [nil, ""])
        .to_a
        .find { |episode| file_present?(episode.cover_url) }

      if first
        meta.update_columns(cover_url: first.cover_url)
      else
        meta.update_columns(cover_url: nil)
        ::VideoRoom::CoverFetcher.fetch!(meta)
      end
    end

    def file_present?(url)
      return false if url.blank?
      return true if url.start_with?("http")

      File.exist?(File.join(Rails.root, "public", url))
    end
  end
end
