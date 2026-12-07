# frozen_string_literal: true

require "net/http"
require "tempfile"

module ::VideoRoom
  # 外站视频的封面：抓到封面图并存到本站 uploads，记下本地地址。
  #
  # 为什么要存本地：
  #   1. B 站封面地址带防盗链（Referer 校验），直接放 <img src> 会 403
  #   2. 外站图随时可能失效或改地址，站内卡片不该跟着坏
  #   3. 站内地址可以走 Discourse 的图片代理与缓存
  #
  # 抓取路径（按可靠性排序，能拿到就停）：
  #   B 站：api.bilibili.com 的 data.pic → 手机版页面 og:image
  #   YouTube：i.ytimg.com 的 hqdefault.jpg（一定存在，不用解析页面）
  #
  # 所有失败都返回 nil，不抛：封面缺了卡片显示占位，功能不受影响。
  class CoverFetcher
    # B 站的 WAF 对浏览器 UA 返回挑战页，只认朴素 UA
    BILIBILI_UA = "curl/8.5.0"
    MOBILE_UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
    # B 站图片服务器校验 Referer
    BILIBILI_REFERER = "https://www.bilibili.com/"

    TIMEOUTS = { open: 3, read: 6 }.freeze
    MAX_BYTES = 8.megabytes

    def self.fetch!(meta)
      new(meta).fetch!
    end

    def initialize(meta = nil)
      @meta = meta
    end

    # 抓封面并存本地，成功时把地址写回 meta 并返回。
    def fetch!
      return @meta.cover_url if @meta.cover_url.present?

      pic_url =
        case @meta.source_kind
        when "bilibili"
          bilibili_pic(@meta.source_url)
        when "youtube"
          youtube_pic(@meta.source_url)
        end
      return nil if pic_url.blank?

      local = upload(pic_url)
      return nil if local.blank?

      @meta.update!(cover_url: local)
      local
    end

    private

    def bilibili_pic(source_url)
      bvid = source_url.to_s[/(BV[0-9A-Za-z]{10})/, 1]
      av = source_url.to_s[%r{/video/av(\d+)}i, 1]

      from_api(bvid: bvid, av: av) || from_mobile_page(bvid)
    end

    def from_api(bvid:, av:)
      query = av ? "aid=#{av}" : "bvid=#{bvid}"
      body = http_get("https://api.bilibili.com/x/web-interface/view?#{query}", ua: BILIBILI_UA)
      return nil if body.blank? || !body.lstrip.start_with?("{")

      json = JSON.parse(body)
      return nil unless json["code"] == 0

      json.dig("data", "pic").to_s.sub(%r{\Ahttp://}, "https://").presence
    rescue JSON::ParserError
      nil
    end

    def from_mobile_page(bvid)
      return nil if bvid.blank?

      html = http_get("https://m.bilibili.com/video/#{bvid}", ua: MOBILE_UA)
      return nil if html.blank?

      html = html.dup.force_encoding(Encoding::UTF_8)
      html = html.scrub("") unless html.valid_encoding?
      html[/property="og:image"\s+content="([^"]*)"/m, 1].to_s.sub(%r{\Ahttp://}, "https://").presence
    end

    # YouTube 的 hqdefault 是固定地址，不需要解析页面。
    def youtube_pic(source_url)
      id = source_url.to_s[/[?&]v=([\w-]{6,})/, 1] || source_url.to_s[%r{/([\w-]{6,})\z}, 1]
      id.present? ? "https://i.ytimg.com/vi/#{id}/hqdefault.jpg" : nil
    end

    # 下载并存进 uploads。文件名固定，同一帖重复跑不会产生第二份。
    def upload(pic_url, key: nil)
      body = http_get_binary(pic_url)
      return nil if body.blank?

      # 文件名固定，同一帖 / 同一支视频重复跑不会产生第二份
      name = key.presence || @meta&.topic_id || "episode"
      safe = name.to_s.gsub(/[^0-9A-Za-z_-]/, "")

      tmp = Tempfile.new(["video-room-cover", ".jpg"])
      tmp.binmode
      tmp.write(body)
      tmp.close

      file = File.open(tmp.path)
      created =
        ::UploadCreator.new(
          file,
          "video-room-cover-#{safe}.jpg",
          skip_validations: true,
        ).create_for(::Discourse.system_user.id)
      file.close
      tmp.unlink

      created&.url
    rescue StandardError => e
      Rails.logger.warn(
        "[video-room] cover upload failed for #{key || @meta&.topic_id}: #{e.message}",
      )
      nil
    end

    def http_get(url, ua:)
      res = request(url, ua: ua)
      return nil unless res.is_a?(Net::HTTPSuccess)

      res.body.to_s
    rescue StandardError
      nil
    end

    def http_get_binary(url)
      res = request(url, ua: MOBILE_UA, referer: BILIBILI_REFERER)
      return nil unless res.is_a?(Net::HTTPSuccess)

      body = res.body.to_s
      return nil if body.bytesize > MAX_BYTES

      body
    rescue StandardError
      nil
    end

    def request(url, ua:, referer: nil)
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = TIMEOUTS[:open]
      http.read_timeout = TIMEOUTS[:read]

      req = Net::HTTP::Get.new(uri)
      req["User-Agent"] = ua
      req["Referer"] = referer if referer
      http.request(req)
    end
  end
end
