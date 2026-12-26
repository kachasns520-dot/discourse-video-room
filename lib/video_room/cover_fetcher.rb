# frozen_string_literal: true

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
    MAX_TEXT_BYTES = 4.megabytes
    ALLOWED_API_HOSTS = %w[api.bilibili.com m.bilibili.com].freeze
    ALLOWED_IMAGE_HOSTS = %w[hdslb.com biliimg.com ytimg.com].freeze

    def self.fetch!(meta)
      new(meta).fetch!
    end

    # 按「哪一集」抓封面。
    #
    # 和 fetch! 的区别是不能复用 TopicMeta：
    # 一份合集里每一集是不同视频，封面各不相同，
    # 只抓帖子级那一张会让整排封面长得一样。
    def self.fetch_for_video!(kind:, video_id:, post: nil)
      new(nil).fetch_for!(kind: kind, video_id: video_id, post: post)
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

      local = upload(pic_url, post: topic_first_post)
      return nil if local.blank?

      @meta.update!(cover_url: local)
      local
    end

    # 单独一集的封面。file（本站上传的视频）没有外部封面可取，返回 nil。
    def fetch_for!(kind:, video_id:, post: nil)
      pic_url =
        case kind.to_s
        when "bilibili"
          bilibili_pic(video_id)
        when "youtube"
          youtube_pic(video_id)
        end
      return nil if pic_url.blank?

      upload(pic_url, key: episode_key(kind: kind, video_id: video_id), post: post)
    end

    private

    # 文件名用视频号，不把整条地址塞进文件名（地址里带 & 和 ? 会被滤成乱码）。
    def episode_key(kind:, video_id:)
      source = video_id.to_s
      case kind.to_s
      when "bilibili"
        source[/(BV[0-9A-Za-z]{10})/, 1] || source[%r{/video/av(\d+)}i, 1] || source
      when "youtube"
        source[/[?&]v=([\w-]{6,})/, 1] || source[%r{/([\w-]{6,})\z}, 1] || source
      else
        source
      end
    end

    def bilibili_pic(source_url)
      source = source_url.to_s
      bvid = source[/(BV[0-9A-Za-z]{10})/, 1]
      # 有些老数据只存了后 10 位（少了 BV 前缀），补回来再查
      bvid ||= "BV#{source}" if source.match?(/\A[0-9A-Za-z]{10}\z/)
      av = source[%r{/video/av(\d+)}i, 1]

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
      html[/property="og:image"\s+content="([^"]*)"/m, 1]
        .to_s
        .sub(%r{\Ahttp://}, "https://")
        .presence
    end

    # YouTube 的 hqdefault 是固定地址，不需要解析页面。
    def youtube_pic(source_url)
      id = source_url.to_s[/[?&]v=([\w-]{6,})/, 1] || source_url.to_s[%r{/([\w-]{6,})\z}, 1]
      id.present? ? "https://i.ytimg.com/vi/#{id}/hqdefault.jpg" : nil
    end

    # 下载并存进 uploads。文件名固定，同一帖重复跑不会产生第二份。
    def upload(pic_url, key: nil, post: nil)
      post ||= topic_first_post if @meta

      body = http_get_binary(pic_url)
      return nil if body.blank?

      # UploadCreator 按 sha1 去重，会直接返回一条已存在的记录。
      # 如果那条记录的文件早被清理掉了，拿回来还是空地址，
      # 所以先把它删掉，让下面重新落一份文件。
      # 用 delete 而不是 destroy：destroy 走回调、记录还在，
      # UploadCreator 再次按 sha1 去重时会把这条「有记录没文件」的旧记录
      # 直接返回，文件于是一直补不回来（实测就是这样卡住的）。
      sha1 = Digest::SHA1.hexdigest(body)
      stale = ::Upload.find_by(sha1: sha1)
      if stale && !local_file_present?(stale.url)
        ::UploadReference.where(upload_id: stale.id).delete_all
        stale.delete
      end

      # 文件名固定，同一帖 / 同一支视频重复跑不会产生第二份
      name = key.presence || @meta&.topic_id || "episode"
      safe = name.to_s.gsub(/[^0-9A-Za-z_-]/, "")

      tmp = Tempfile.new(%w[video-room-cover .jpg])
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

      # UploadCreator 按 sha1 去重时直接返回已有记录，不检查文件还在不在。
      # 记录在、文件没了的时候它会把这个空壳返回来，封面就永远补不上。
      # 所以这里自己保证「有记录就有文件」。
      ensure_file!(created, body)

      # 必须挂到帖子上。不挂的话它就是「孤儿上传」，
      # Discourse 的清理任务会把文件删掉，只留下一条指向空文件的地址。
      attach_to_post(created, post)

      created&.url
    rescue StandardError => e
      Rails.logger.warn(
        "[video-room] cover upload failed for #{key || @meta&.topic_id}: #{e.message}",
      )
      nil
    end

    def topic_first_post
      return nil if @meta&.topic_id.blank?
      ::Post.find_by(topic_id: @meta.topic_id, post_number: 1)
    end

    # 去重返回的记录可能没有文件：把刚下载的字节写回去。
    def ensure_file!(upload, body)
      return if upload.nil? || body.blank?

      path = Discourse.store.path_for(upload)
      return if path.blank? || File.exist?(path)

      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, body)
      upload.update_columns(filesize: body.bytesize, url: upload.url)
    rescue StandardError => e
      Rails.logger.warn("[video-room] cover file write failed: #{e.message}")
    end

    def local_file_present?(url)
      return false if url.blank?
      return true if url.start_with?("http")

      File.exist?(File.join(Rails.root, "public", url))
    end

    def attach_to_post(upload, post)
      return if upload.nil? || post.nil?
      return if ::UploadReference.exists?(upload_id: upload.id, target: post)

      ::UploadReference.create!(upload: upload, target: post)
    rescue StandardError => e
      Rails.logger.warn("[video-room] cover reference failed: #{e.message}")
    end

    def http_get(url, ua:)
      res =
        SafeHttp.get(
          url,
          ua: ua,
          allowed_hosts: ALLOWED_API_HOSTS,
          max_bytes: MAX_TEXT_BYTES,
          timeout: TIMEOUTS,
        )
      res.ok? ? res.body.to_s : nil
    rescue SafeHttp::Error
      nil
    end

    def http_get_binary(url)
      # 图片 CDN 和 API 的防盗链规则相反，这里必须分开：
      #
      # i*.hdslb.com 的实测结果是「不带 Referer 返回 200，带 Referer 返回 403」，
      # 而浏览器请求 <img> 一定会带 Referer —— 这也正是封面只能下载成本站
      # uploads、不能直接引用外链的原因。
      #
      # 所以下载图片这一步一个 Referer 都不能带：带上就被 403，
      # 之前封面一直补不上、只能人工跑一遍脚本，根因就是这里。
      res =
        SafeHttp.get(
          url,
          ua: MOBILE_UA,
          allowed_hosts: ALLOWED_IMAGE_HOSTS,
          max_bytes: MAX_BYTES,
          timeout: TIMEOUTS,
        )
      return nil unless res.ok?

      body = res.body.to_s
      return nil if body.bytesize < 1024
      return nil unless image_body?(body)

      body
    rescue SafeHttp::Error
      nil
    end

    # 只接受常见图片格式的魔数，防止把 HTML/脚本当 .jpg 存进 uploads。
    def image_body?(body)
      head = body.b.byteslice(0, 12).to_s
      head.start_with?("\xFF\xD8\xFF".b, "\x89PNG\r\n\x1A\n".b, "GIF87a".b, "GIF89a".b) ||
        (head.start_with?("RIFF".b) && head.byteslice(8, 4) == "WEBP".b)
    end
  end
end
