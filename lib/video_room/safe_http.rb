# frozen_string_literal: true

require "ipaddr"
require "net/http"
require "openssl"
require "resolv"
require "uri"

module ::VideoRoom
  # 所有对外发起的 HTTP 下载都走这里：
  #   · 只允许 http/https，拒绝带用户名密码的地址
  #   · 主机必须命中白名单（支持子域后缀，例如 hdslb.com 管 i0.hdslb.com）
  #   · 解析到的每个 IP 都要过黑名单（回环、内网、链路本地、云元数据地址、多播等）
  #   · 实际连接固定在已校验的那个 IP 上（防 DNS rebinding）
  #   · 不跟随重定向；流式读取，超出大小上限立刻中止（不会先把整包读进内存）
  module SafeHttp
    class Error < StandardError
    end
    class BlockedError < Error
    end
    class TooLargeError < Error
    end

    Response =
      Struct.new(:status, :content_type, :content_encoding, :body, keyword_init: true) do
        def ok?
          status.to_i.between?(200, 299)
        end
      end

    TIMEOUTS = { open: 5, read: 15 }.freeze

    BLOCKED_RANGES =
      %w[
        0.0.0.0/8
        10.0.0.0/8
        100.64.0.0/10
        127.0.0.0/8
        169.254.0.0/16
        172.16.0.0/12
        192.0.0.0/24
        192.0.2.0/24
        192.168.0.0/16
        198.18.0.0/15
        198.51.100.0/24
        203.0.113.0/24
        224.0.0.0/4
        240.0.0.0/4
        ::/128
        ::1/128
        fc00::/7
        fe80::/10
        ff00::/8
      ].map { |cidr| IPAddr.new(cidr) }.freeze

    module_function

    def blocked_ip?(ip)
      address = IPAddr.new(ip.to_s)
      address = address.native if address.ipv6? && address.ipv4_mapped?
      BLOCKED_RANGES.any? { |range| range.family == address.family && range.include?(address) }
    rescue IPAddr::InvalidAddressError
      true
    end

    def host_allowed?(host, allowed_hosts)
      return false if host.blank? || allowed_hosts.blank?

      host = host.to_s.downcase.delete_suffix(".")
      Array(allowed_hosts).any? do |allowed|
        allowed = allowed.to_s.downcase.delete_suffix(".")
        host == allowed || host.end_with?(".#{allowed}")
      end
    end

    # 校验地址并解析出要连接的 IP；任何一步不过就抛 BlockedError。
    def validate!(url, allowed_hosts:)
      uri = URI.parse(url.to_s)
      raise BlockedError, "unsupported scheme" if %w[http https].exclude?(uri.scheme)
      raise BlockedError, "userinfo is not allowed" if uri.userinfo.present?
      raise BlockedError, "missing host" if uri.host.blank?
      raise BlockedError, "host not allowed" unless host_allowed?(uri.host, allowed_hosts)

      addresses = Resolv.getaddresses(uri.host)
      raise BlockedError, "host did not resolve" if addresses.empty?
      raise BlockedError, "blocked address" if addresses.any? { |ip| blocked_ip?(ip) }

      [uri, addresses.first]
    rescue URI::InvalidURIError => e
      raise BlockedError, e.message
    end

    def get(
      url,
      ua:,
      allowed_hosts:,
      max_bytes: 8.megabytes,
      timeout: TIMEOUTS,
      referer: nil,
      accept_encoding: nil
    )
      uri, ip = validate!(url, allowed_hosts: allowed_hosts)

      http = Net::HTTP.new(uri.host, uri.port)
      http.ipaddr = ip
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = timeout[:open]
      http.read_timeout = timeout[:read]
      http.max_retries = 0

      request = Net::HTTP::Get.new(uri.request_uri)
      request["User-Agent"] = ua
      request["Referer"] = referer if referer
      request["Accept-Encoding"] = accept_encoding if accept_encoding

      body = +""
      status = nil
      content_type = nil
      content_encoding = nil
      http.request(request) do |response|
        status = response.code.to_i
        content_type = response["content-type"].to_s
        content_encoding = response["content-encoding"].to_s
        raise BlockedError, "redirect is not allowed" if response.is_a?(Net::HTTPRedirection)

        next unless response.is_a?(Net::HTTPSuccess)

        response.read_body do |chunk|
          body << chunk
          raise TooLargeError, "response exceeds #{max_bytes} bytes" if body.bytesize > max_bytes
        end
      end

      Response.new(status:, content_type:, content_encoding:, body:)
    rescue Net::OpenTimeout,
           Net::ReadTimeout,
           Timeout::Error,
           SocketError,
           SystemCallError,
           OpenSSL::SSL::SSLError => e
      raise Error, e.message
    end
  end
end
