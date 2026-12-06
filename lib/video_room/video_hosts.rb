# frozen_string_literal: true

module ::VideoRoom
  module VideoHosts

    # 这一行是不是「一条视频地址」：正文里识别视频和隐藏纯地址行共用这一份判定，
    # 避免两边各写一套扩展名清单。
    MEDIA_FILE = /\.(mp4|webm|m4v|mov|ogv|m3u8)\z/i

    def self.video_source?(value)
      text = value.to_s.strip
      return false if text.empty?

      # 只看路径部分：站内相对地址（/kpann-hls/index.m3u8）没有 host，
      # 站外绝对地址的查询串（?token=…）也不该影响判断。
      path = text.split(/[?#]/).first.to_s
      MEDIA_FILE.match?(path)
    end

    def self.allowed?(value)
      uri = URI.parse(value.to_s)
      unless %w[http https].include?(uri.scheme) && uri.host.present? && uri.userinfo.nil?
        return false
      end
      hosts =
        SiteSetting
          .video_room_allowed_video_hosts
          .split("|")
          .map { |host| host.downcase.delete_suffix(".") }
      hosts.include?(uri.host.downcase.delete_suffix("."))
    rescue URI::InvalidURIError
      false
    end
  end
end
