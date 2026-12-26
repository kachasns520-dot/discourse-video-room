# frozen_string_literal: true

require "nokogiri"

module ::VideoRoom
  # 从一个视频帖的首楼 HTML 里算出封面与平台。
  #
  # 只认核心自己渲染出来的节点，和前端 assets/javascripts/discourse/lib/video-sources.js
  # 用同一套判据（那边认不出来就跳过，这边也跳过）：
  #   1. div.video-placeholder-container[data-video-src]   站内上传
  #   2. video[src] 或 video > source[src]                 直接写了地址的 video
  #   3. .youtube-onebox[data-video-id]                    YouTube
  #   4. a[href] 里的 bilibili BV/av 号                     B 站
  #
  # 封面来源按平台：
  #   file      <video poster> 有就用，没有就 nil（前端会显示占位）
  #   youtube   https://i.ytimg.com/vi/<id>/hqdefault.jpg（一定存在，不用发请求）
  #   bilibili  nil（跨域拿不到，卡片用占位）
  #
  # 时长不在这里算：站内视频要等前端 loadedmetadata，由接口回传。
  class TopicMetaParser
    Result = Struct.new(:kind, :cover_url, :source_url, keyword_init: true)

    MEDIA_FILE = /\.(mp4|webm|m4v|mov|ogv|m3u8)\z/i
    BILIBILI_BV = /(BV[0-9A-Za-z]{10})/
    BILIBILI_AV = %r{/video/av(\d+)}i

    def self.parse(cooked)
      new(cooked).parse
    end

    # 解析并落库。帖子烘焙时调用；也用于按需补算。
    #
    # 不覆盖已有的 duration_ms：时长只有前端能测，
    # 重新解析 HTML 不能把它冲掉。
    def self.sync!(topic, cooked)
      return if topic.nil?

      result = parse(cooked)
      meta = ::VideoRoom::TopicMeta.find_or_initialize_by(topic_id: topic.id)

      if result.nil?
        # 首楼里没有能认出来的视频：清掉封面与来源，但保留时长（历史值可能仍有效）
        meta.assign_attributes(
          cover_url: nil,
          source_kind: nil,
          source_url: nil,
          parsed_at: Time.zone.now,
        )
      else
        meta.assign_attributes(
          cover_url: result.cover_url,
          source_kind: result.kind,
          source_url: result.source_url,
          parsed_at: Time.zone.now,
        )
      end

      meta.save! if meta.new_record? || meta.changed?

      # B 站的封面要另外去抓（api / 手机版页面），放后台：
      # 发帖不该等外部请求，B 站还可能把人挡几秒。
      # YouTube 的封面地址上面已经算好写进 cover_url，不用再抓。
      if meta.cover_url.blank? && meta.source_kind == "bilibili"
        ::Jobs.enqueue(:video_room_fetch_cover, topic_id: topic.id)
      end

      meta
    rescue StandardError => e
      Rails.logger.warn(
        "[video-room] topic meta parse failed for topic #{topic&.id}: #{e.class}: #{e.message}",
      )
      nil
    end

    def initialize(cooked)
      @cooked = cooked.to_s
    end

    def parse
      return nil if @cooked.blank?

      doc = Nokogiri::HTML5.fragment(@cooked)

      parse_file(doc) || parse_youtube(doc) || parse_bilibili(doc)
    end

    private

    # 站内上传：核心渲染成 div.video-placeholder-container[data-video-src]
    def parse_file(doc)
      node = doc.at_css("div.video-placeholder-container[data-video-src]")
      if node
        src = node["data-video-src"].to_s
        return nil if src.blank?
        thumbnail = node["data-video-thumbnail"].presence
        thumbnail = nil unless thumbnail.nil? ||
          ::VideoRoom::VideoHosts.allowed_cover_url?(thumbnail)
        return Result.new(kind: "file", cover_url: thumbnail, source_url: src)
      end

      # 正文里手写 <video><source src>：地址在子节点
      video = doc.at_css("video")
      return nil unless video

      src = video["src"].presence || video.at_css("source[src]")&.[]("src").presence
      return nil if src.blank? || !MEDIA_FILE.match?(src.split(/[?#]/).first.to_s)
      return nil unless ::VideoRoom::VideoHosts.allowed_media_url?(src)

      poster = video["poster"].presence
      poster = nil unless poster.nil? || ::VideoRoom::VideoHosts.allowed_cover_url?(poster)

      Result.new(kind: "file", cover_url: poster, source_url: src)
    end

    def parse_youtube(doc)
      node = doc.at_css(".youtube-onebox[data-video-id]")
      return nil unless node

      id = node["data-video-id"].to_s
      return nil if id.blank?

      Result.new(
        kind: "youtube",
        # hqdefault 一定存在；maxresdefault 对老视频会 404，不用它。
        cover_url: "https://i.ytimg.com/vi/#{id}/hqdefault.jpg",
        source_url: "https://www.youtube.com/watch?v=#{id}",
      )
    end

    # B 站有两种渲染形态：
    #   1. onebox 成功：<iframe class="bilibili-onebox" src="...bvid=BVxxx...">
    #      BV 号在 src 的查询参数里，不在 href 里
    #   2. onebox 失败/纯链接：<a href="https://www.bilibili.com/video/BVxxx">
    def parse_bilibili(doc)
      doc
        .css("iframe[src], a[href]")
        .each do |node|
          url = (node["src"] || node["href"]).to_s
          next unless url.match?(/bilibili\.com|b23\.tv/)

          bv = url[BILIBILI_BV, 1]
          av = url[BILIBILI_AV, 1]
          next if bv.nil? && av.nil?

          return(
            Result.new(
              kind: "bilibili",
              cover_url: nil,
              source_url:
                (
                  if bv
                    "https://www.bilibili.com/video/#{bv}"
                  else
                    "https://www.bilibili.com/video/av#{av}"
                  end
                ),
            )
          )
        end
      nil
    end
  end
end
