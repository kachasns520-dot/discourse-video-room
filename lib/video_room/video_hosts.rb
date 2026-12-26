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

    def self.allowed_hosts
      SiteSetting
        .video_room_allowed_video_hosts
        .to_s
        .split("|")
        .map { |host| host.downcase.delete_suffix(".") }
        .reject(&:blank?)
    end

    def self.site_host
      host = URI.parse(Discourse.base_url.to_s).host
      host&.downcase&.delete_suffix(".")
    rescue URI::InvalidURIError, ArgumentError
      nil
    end

    def self.site_host?(host)
      host.present? && site_host.present? && host.to_s.downcase.delete_suffix(".") == site_host
    end

    def self.allowed?(value)
      uri = URI.parse(value.to_s)
      unless %w[http https].include?(uri.scheme) && uri.host.present? && uri.userinfo.nil?
        return false
      end

      allowed_hosts.include?(uri.host.downcase.delete_suffix("."))
    rescue URI::InvalidURIError
      false
    end

    # 视频地址白名单：本站相对路径、本站绝对地址、或后台配置的外站域名。
    # 服务端解析（分集 / 封面）与前端渲染共用这一份判据。
    def self.allowed_media_url?(value)
      text = value.to_s.strip
      return false if text.empty?

      if text.start_with?("//")
        host = text.sub(%r{\A//}, "").split("/").first.to_s.split(":").first
        return site_host?(host)
      end

      uri = URI.parse(text)
      if uri.scheme.nil?
        return text.start_with?("/") && uri.host.nil?
      end

      return false if %w[http https].exclude?(uri.scheme)
      return false if uri.userinfo.present? || uri.host.blank?

      site_host?(uri.host) || allowed_hosts.include?(uri.host.downcase.delete_suffix("."))
    rescue URI::InvalidURIError
      false
    end

    # 封面只接受本站相对路径或本站绝对地址（外站封面要先由服务端下载成本站 uploads）。
    def self.allowed_cover_url?(value)
      text = value.to_s.strip
      return false if text.empty?

      if text.start_with?("//")
        host = text.sub(%r{\A//}, "").split("/").first.to_s.split(":").first
        return site_host?(host)
      end

      uri = URI.parse(text)
      return text.start_with?("/") && uri.host.nil? if uri.scheme.nil?
      return false if %w[http https].exclude?(uri.scheme)
      return false if uri.userinfo.present? || uri.host.blank?

      site_host?(uri.host)
    rescue URI::InvalidURIError
      false
    end
  end
end
