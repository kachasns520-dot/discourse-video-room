# frozen_string_literal: true

module ::VideoRoom
  # 把首楼里的每一集同步进 video_room_episodes。
  #
  # 顺序与 id 从 HTML 解析（和前端 videoSources 同一套判据）；
  # 标题与封面按平台补：
  #   YouTube  onebox 自带 data-video-title 与缩略图，直接取
  #   B 站     iframe 只有 bvid，标题在上一段正文里，封面要问接口
  # 拿不到就留空，前端退成「第 N 集」，不编造。
  class EpisodeSync
    # 与前端 video-sources.js 的判据保持一致
    YT_ONBOX = /youtube-onebox/
    BILI_IFRAME = /bilibili-onebox/
    MEDIA_FILE = /\.(mp4|webm|m4v|mov|ogv|m3u8)\z/i

    def self.sync!(topic, cooked)
      new(topic, cooked).sync!
    end

    def initialize(topic, cooked)
      @topic = topic
      @cooked = cooked.to_s
    end

    def sync!
      return if @topic.nil? || @cooked.blank?

      doc = Nokogiri::HTML5.fragment(@cooked)
      rows = collect(doc)
      return if rows.empty?

      # 先记下已经抓到的封面/时长，重新解析时不能把它们冲掉
      existing = ::VideoRoom::Episode.where(topic_id: @topic.id).index_by(&:position)

      rows.each_with_index do |row, index|
        episode =
          ::VideoRoom::Episode.find_or_initialize_by(
            topic_id: @topic.id,
            position: index,
          )

        episode.kind = row[:kind]
        episode.video_id = row[:video_id]
        episode.title = row[:title] if row[:title].present?
        episode.cover_url = row[:cover] if row[:cover].present?

        # 旧的保留值不能用新解析的空值覆盖
        if episode.title.blank?
          episode.title = existing[index]&.title
        end
        if episode.cover_url.blank?
          episode.cover_url = existing[index]&.cover_url
        end
        episode.duration_ms ||= existing[index]&.duration_ms

        episode.save! if episode.new_record? || episode.changed?
      end

      # 集数变少时把多余的删掉
      ::VideoRoom::Episode.where(topic_id: @topic.id).where("position >= ?", rows.size).delete_all
    rescue StandardError => e
      Rails.logger.warn(
        "[video-room] episode sync failed for topic #{@topic&.id}: #{e.class}: #{e.message}",
      )
      nil
    end

    private

    # 按文档顺序取出每一集，标题从紧挨着的上一段文字里拿。
    def collect(doc)
      rows = []
      seen = {}

      doc.traverse do |node|
        next unless node.element?

        row =
          if node["class"].to_s.include?("youtube-onebox")
            youtube_row(node)
          elsif node.name == "iframe" && node["src"].to_s.match?(/bilibili\.com/)
            bilibili_row(node)
          elsif node.name == "video"
            file_row(node)
          end

        next if row.nil?

        key = "#{row[:kind]}:#{row[:video_id] || row[:src]}"
        next if seen[key]
        seen[key] = true
        rows << row
      end

      rows
    end

    def youtube_row(node)
      id = node["data-video-id"].to_s
      return nil if id.blank?

      {
        kind: "youtube",
        video_id: id,
        title: node["data-video-title"].presence,
        cover: "https://i.ytimg.com/vi/#{id}/hqdefault.jpg",
      }
    end

    def bilibili_row(node)
      src = node["src"].to_s
      bv = src[/(BV[0-9A-Za-z]{10})/, 1]
      av = src[%r{/video/av(\d+)}, 1]
      return nil if bv.nil? && av.nil?

      {
        kind: "bilibili",
        video_id: bv || "av#{av}",
        # iframe 本身没有标题；标题在紧挨着的上一段文字里
        title: preceding_label(node),
        cover: nil,
      }
    end

    def file_row(node)
      src = node["src"].presence || node.at_css("source[src]")&.[]("src").presence
      return nil if src.blank? || !MEDIA_FILE.match?(src.split(/[?#]/).first.to_s)

      { kind: "file", video_id: nil, title: node["title"].presence, cover: node["poster"].presence }
    end

    # 「01 BABYMONSTER · INTRO + DESERVE + CHOOM」这一段就是这一集的标题。
    #
    # 结构是 <p>01 某团 · 某曲<br><iframe ...></iframe></p>：
    # 标题是 iframe 之前那些文本节点拼起来的，<br> 之后就是 iframe。
    # 直接取「同一段落里、iframe 之前的文本」，不靠字符串替换去猜。
    def preceding_label(node)
      paragraph = node.ancestors("p").first
      return nil if paragraph.nil?

      parts = []
      paragraph.children.each do |child|
        break if child == node || child.ancestors.include?(node)
        break if child.name == "iframe"

        text = child.text.to_s.strip
        parts << text if text.present?
      end

      label = parts.join(" ").squeeze(" ").strip
      # 去掉开头的编号（01 / 1. / ① 之类），保留团体与曲名
      label.sub(/\A(?:\d{1,2}[.\s]*|[①-⑳]\s*)/, "").presence
    end
  end
end
