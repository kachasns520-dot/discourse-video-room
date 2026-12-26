# frozen_string_literal: true

module ::VideoRoom
  # 把首楼里的每一集同步进 video_room_episodes。
  #
  # 顺序与 id 从 HTML 解析（和前端 videoSources 同一套判据）；
  # 标题与封面按平台补：
  #   YouTube  onebox 自带 data-video-title 与缩略图，直接取
  #   B 站     iframe / onebox 卡片里有 bvid，标题在紧挨着的上一段正文里，
  #            封面在 onebox 的 <img> 里；没有卡片时交给后台任务去接口抓
  # 拿不到就留空，前端退成「第 N 集」，不编造。
  class EpisodeSync
    # 与前端 video-sources.js 的判据保持一致
    YT_ONBOX = /youtube-onebox/
    BILI_IFRAME = /bilibili-onebox/
    MEDIA_FILE = /\.(mp4|webm|m4v|mov|ogv|m3u8)\z/i

    def self.sync!(topic, cooked)
      new(topic, cooked).sync!
    end

    # 表里还没有这一帖的集时按首楼正文补一次。
    # 用途：老帖子从没重烘焙过、或者功能上线前就发过的帖。
    # 已经有了就什么都不做（不覆盖已有的标题与封面）。
    def self.ensure!(topic)
      return if topic.nil?

      cooked = ::Post.where(topic_id: topic.id, post_number: 1).pick(:cooked)
      return if cooked.blank?

      sync!(topic, cooked)
    end

    # 抓完封面写回对应的集。
    #
    # 后台任务（Jobs::VideoRoomFetchCover）只认 TopicMeta，抓回来的是「这一帖的封面」；
    # 合集里第 2 集是 B 站时，这一张属于那一集，不属于整帖。
    # 所以在集级别记一次抓取结果，下一屏打开合集就能看到封面。
    def self.apply_cover!(topic_id:, video_id:, cover_url:)
      return if topic_id.blank? || video_id.blank? || cover_url.blank?

      # 这里必须写全 ::VideoRoom::Episode：apply_cover! 是普通类方法，
      # 裸写 where 在 ActiveRecord 子类里才有，在这个类里会 NoMethodError。
      # 不做「只填空值」的限制：地址可能还在、文件已经被清理掉了，
      # 那种坏地址也必须能覆盖。任务侧只会对 cover_missing? 的集调用本方法。
      ::VideoRoom::Episode.where(topic_id: topic_id, video_id: video_id).update_all(
        cover_url: cover_url,
        updated_at: Time.zone.now,
      )
    end

    def initialize(topic, cooked)
      @topic = topic
      @cooked = cooked.to_s
    end

    def sync!
      return if @topic.nil? || @cooked.blank?

      doc = Nokogiri::HTML5.fragment(@cooked)
      rows = collect(doc)
      if rows.empty?
        ::VideoRoom::Episode.where(topic_id: @topic.id).delete_all
        return
      end

      # 先记下已经抓到的封面/时长，重新解析时不能把它们冲掉
      existing =
        ::VideoRoom::Episode
          .where(topic_id: @topic.id)
          .index_by(&:position)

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
      ::VideoRoom::Episode
        .where(topic_id: @topic.id)
        .where("position >= ?", rows.size)
        .delete_all

      # B 站那几集没有封面（卡片没图、或只有纯链接）时排队去抓。
      # 一次只排一个任务：后台按帖抓一次，再把结果回填到缺封面的集。
      enqueue_cover_fetch
    rescue StandardError => e
      Rails.logger.warn(
        "[video-room] episode sync failed for topic #{@topic&.id}: #{e.class}: #{e.message}",
      )
      nil
    end

    private

    def enqueue_cover_fetch
      missing =
        ::VideoRoom::Episode.where(topic_id: @topic.id).select(&:cover_missing?)
      return if missing.empty?

      ::Jobs.enqueue(:video_room_fetch_cover, topic_id: @topic.id)
    end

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
          elsif node.name == "aside" && onebox_bilibili_link(node)
            # B 站 onebox 卡片：BV 号在卡片里那条链接上，标题在 h3，封面在缩略图
            bilibili_row(onebox_bilibili_link(node))
          elsif node.name == "video"
            file_row(node)
          elsif node.name == "a" && media_href(node)
            # 正文里写的是 <a href="...mp4/m3u8">（核心把裸地址降级成普通链接）：
            # 与前端 videoSources 同一套判据，否则这一集在服务端就丢了。
            file_row(node, src: media_href(node))
          end

        next if row.nil?

        key = "#{row[:kind]}:#{row[:video_id] || row[:src]}"
        next if seen[key]
        seen[key] = true
        rows << row
      end

      rows
    end

    # 卡片里指向 B 站的那条链接；不是 B 站卡片就返回 nil。
    def onebox_bilibili_link(node)
      return nil if node["class"].to_s.exclude?("onebox")

      node.at_css("a[href*='bilibili.com'], a[href*='b23.tv']")
    end

    def youtube_row(node)
      id = node["data-video-id"].to_s
      return nil if id.blank?

      {
        kind: "youtube",
        video_id: id,
        title: node["data-video-title"].presence,
        # 优先用 onebox 自己那张缩略图：它是核心在发帖时抓下来存进本站 uploads 的，
        # 与列表页封面同源、不依赖外站，也不会因为外站墙了变成空块。
        # 拿不到才退回 i.ytimg.com 的固定地址。
        cover: onebox_image(node) || "https://i.ytimg.com/vi/#{id}/hqdefault.jpg",
      }
    end

    # 节点自己的缩略图（onebox 卡片 / YouTube 卡片都有）。
    def onebox_image(node)
      node.at_css("img")&.[]("src").presence
    end

    def bilibili_row(node)
      src = (node["src"] || node["href"]).to_s
      bv = src[/(BV[0-9A-Za-z]{10})/, 1]
      av = src[%r{/video/av(\d+)}, 1]
      return nil if bv.nil? && av.nil?

      {
        kind: "bilibili",
        video_id: bv || "av#{av}",
        # iframe 本身没有标题；标题在紧挨着的上一段文字里
        title: preceding_label(node),
        # onebox 卡片里那张图就是它自己的封面（已经转过本站 uploads）；
        # 纯 iframe 没有图，留给后台任务去接口抓
        cover: onebox_cover(node),
      }
    end

    # onebox 卡片的缩略图。iframe 形态没有图，返回 nil。
    #
    # 传进来的 node 可能是卡片里的链接，所以要往上层找卡片；卡片自己就是 node 时也算。
    def onebox_cover(node)
      card = node.ancestors("aside.onebox").first
      card ||= node if node.name == "aside" && node["class"].to_s.include?("onebox")
      return nil if card.nil?

      image =
        card.at_css(".aspect-image img") || card.at_css(".onebox-body img") ||
          card.at_css("img")
      image&.[]("src").presence
    end

    # <a href> 指向的媒体文件路径；不是媒体链接就返回 nil。
    #
    # 只认扩展名在 path 上（忽略查询串与锚点）：同一个地址可能带 ?t=12。
    def media_href(node)
      href = node["href"].to_s
      return nil if href.blank?

      path = href.split(/[?#]/).first.to_s
      MEDIA_FILE.match?(path) ? href : nil
    end

    # 站内视频：地址本身就是身份。
    #
    # video_id 这一列对站内视频存的就是播放地址（path 或完整 URL）：
    # 前端拿它当 <video src>，与从正文直接解析出来的那条完全一致。
    # 以前这里留空，前端只能退回自己去解析正文，标题与封面就又丢了。
    def file_row(node, src: nil)
      src ||=
        node["src"].presence || node.at_css("source[src]")&.[]("src").presence
      if src.blank? || !MEDIA_FILE.match?(src.split(/[?#]/).first.to_s)
        return nil
      end
      return nil unless ::VideoRoom::VideoHosts.allowed_media_url?(src)

      poster = node["poster"].presence
      poster = nil unless poster.nil? || ::VideoRoom::VideoHosts.allowed_cover_url?(poster)

      {
        kind: "file",
        video_id: src,
        title: node["title"].presence,
        cover: poster,
      }
    end

    # 「01 BABYMONSTER · INTRO + DESERVE + CHOOM」这一段就是这一集的标题。
    #
    # 结构是 <p>01 某团 · 某曲<br><iframe ...></iframe></p>：
    # 标题是 iframe 之前那些文本节点拼起来的，<br> 之后就是 iframe。
    # 直接取「同一段落里、iframe 之前的文本」，不靠字符串替换去猜。
    def preceding_label(node)
      # onebox 卡片形态：标题就是卡片里 h3 那个链接（先把卡片找出来，
      # 因为算 card 时 node 可能只是卡片里的一条 <a>）
      card = node.name == "aside" ? node : node.ancestors("aside.onebox").first
      if card
        heading = card.at_css(".onebox-body h3 a") || card.at_css(".onebox-body h3")
        return heading&.text&.squeeze(" ")&.strip&.presence
      end

      # 形态一：标题与 iframe 在同一个 <p> 里（中间用 <br> 隔开）
      paragraph = node.ancestors("p").first
      if paragraph
        parts = []
        paragraph.children.each do |child|
          break if child == node || child.ancestors.include?(node)
          break if child.name == "iframe"

          text = child.text.to_s.strip
          parts << text if text.present?
        end

        label = clean_label(parts.join(" "))
        return label if label.present?
      end

      # 形态二：标题自己占一个 <p>，iframe 在下一个兄弟 <p> 里。
      # 帖子常见的写法是「17 CORTIS · …」一行、下一行才是播放器，
      # 这时 ancestors("p") 拿到的是包着 iframe 的那个空段落 —— 找不到标题。
      # 因此往前找最近的一个「有文字、且不是播放器 / 不是日期小标题」的兄弟块。
      sibling_label(node)
    end

    # 往前找最近一个纯文字兄弟块当标题。
    def sibling_label(node)
      block = node.ancestors("p, div").first || node
      cursor = block
      6.times do
        cursor = cursor.previous_element
        break if cursor.nil?

        next if cursor.at_css("iframe, video, .onebox, img")
        next if cursor["class"].to_s.match?(/onebox|lazy-video|video-placeholder/)

        text = cursor.text.to_s.squeeze(" ").strip
        next if text.blank?
        # 「12月6日 第二天」这类是分组小标题，不是某一集的标题
        next if text.match?(/\A\d{1,2}月\d{1,2}日/)

        label = clean_label(text)
        return label if label.present?
      end
      nil
    end

    # 去掉开头的编号（01 / 1. / ① 之类），保留团体与曲名。
    def clean_label(text)
      text.to_s.squeeze(" ").strip.sub(/\A(?:\d{1,2}[.\s]*|[①-⑳]\s*)/, "").presence
    end
  end
end
