# frozen_string_literal: true

require "net/http"
require "json"
require "nokogiri"
require "zlib"
require "stringio"

module ::VideoRoom
  module BilibiliDanmaku
    class FetchError < StandardError
      attr_reader :http_status
      def initialize(message, http_status: nil)
        super(message)
        @http_status = http_status
      end
    end

    PAGELIST = "https://api.bilibili.com/x/player/pagelist"
    COMMENT_HOST = "https://comment.bilibili.com"
    UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148"
    MAX_ENTRIES = 20_000
    STYLE_BOTTOM = 2
    STYLE_TOP = 1
    STYLE_SCROLL = 0

    def self.pages(bvid)
      body = get("#{PAGELIST}?bvid=#{CGI.escape(bvid.to_s)}")
      return [] if body.blank?
      json = JSON.parse(body)
      return [] if json["code"].to_i != 0
      Array(json["data"]).map do |row|
        { cid: row["cid"], page: row["page"].to_i, part: row["part"].to_s, duration: row["duration"].to_i }
      end
    rescue JSON::ParserError
      []
    end

    def self.fetch(bvid, page: 1)
      info = pages(bvid).find { |row| row[:page] == page.to_i }
      return { entries: [], cid: nil, duration: nil, part: nil } if info.nil?
      xml = get("#{COMMENT_HOST}/#{info[:cid]}.xml")
      { entries: parse(xml), cid: info[:cid], duration: info[:duration], part: info[:part] }
    end

    def self.parse(xml)
      return [] if xml.blank?
      doc = Nokogiri::XML(xml)
      rows = []
      doc.css("d").each do |node|
        parts = node["p"].to_s.split(",")
        next if parts.size < 8
        body = node.text.to_s.strip
        next if body.empty?
        rows << {
          at_ms: (parts[0].to_f * 1000).round,
          style: style_for(parts[1].to_i),
          color: color_for(parts[3].to_i),
          ctime: parts[4].to_i,
          user_hash: parts[6].to_s,
          dmid: parts[7].to_s,
          body: body[0, 200],
        }
        break if rows.size >= MAX_ENTRIES
      end
      rows
    end

    def self.style_for(mode)
      case mode
      when 4 then STYLE_BOTTOM
      when 5 then STYLE_TOP
      else STYLE_SCROLL
      end
    end

    def self.color_for(decimal)
      format("#%06x", decimal.to_i & 0xFFFFFF)
    end

    def self.get(url)
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = 8
      http.read_timeout = 20
      request = Net::HTTP::Get.new(uri)
      request["User-Agent"] = UA
      request["Accept-Encoding"] = "gzip, deflate"
      response = http.request(request)
      unless response.is_a?(Net::HTTPSuccess)
        raise FetchError.new("bilibili HTTP #{response.code}", http_status: response.code.to_i)
      end
      body = response.body
      case response["Content-Encoding"].to_s.downcase
      when "gzip"
        Zlib::GzipReader.new(StringIO.new(body)).read
      when "deflate"
        begin
          inflater = Zlib::Inflate.new(-Zlib::MAX_WBITS)
          inflater.inflate(body) + inflater.finish
        rescue Zlib::Error
          Zlib::Inflate.inflate(body)
        end
      else
        body
      end
    rescue FetchError
      raise
    rescue StandardError => e
      raise FetchError.new(e.message)
    end
  end
end
