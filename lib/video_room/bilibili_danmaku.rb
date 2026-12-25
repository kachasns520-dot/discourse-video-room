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
    SEGMENT_API = "https://api.bilibili.com/x/v2/dm/web/seg.so"
    COMMENT_HOST = "https://comment.bilibili.com"
    UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148"
    MAX_ENTRIES = 20_000
    SEGMENT_SECONDS = 360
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

    # XML 仍然保留：它是当前匿名请求能稳定拿到的实时池，也是分段接口
    # 在未登录/o风险时会回退的那份数据。分段接口按 6 分钟一包，能拿到
    # 网页播放器使用的完整实时池；两者按 dmid 合并，不会重复。
    def self.fetch(bvid, page: 1)
      info = pages(bvid).find { |row| row[:page] == page.to_i }
      return { entries: [], cid: nil, duration: nil, part: nil } if info.nil?

      xml_entries = parse(get("#{COMMENT_HOST}/#{info[:cid]}.xml"))
      segment_entries = fetch_segments(info)
      entries = merge_entries(xml_entries, segment_entries).first(MAX_ENTRIES)
      { entries:, cid: info[:cid], duration: info[:duration], part: info[:part] }
    end

    def self.fetch_segments(info)
      return [] if info[:cid].blank? || info[:duration].to_i <= 0

      count = [(info[:duration].to_i + SEGMENT_SECONDS - 1) / SEGMENT_SECONDS, 1].max
      (1..count).flat_map do |index|
        body = get("#{SEGMENT_API}?type=1&oid=#{info[:cid]}&segment_index=#{index}")
        parse_segment(body)
      rescue FetchError => e
        Rails.logger.warn(
          "[video-room] bilibili segment #{index} failed for cid #{info[:cid]}: #{e.message}",
        )
        []
      end
    end

    def self.merge_entries(*groups)
      seen = {}
      groups.flatten.each_with_object([]) do |entry, rows|
        key = entry[:dmid].presence || "#{entry[:at_ms]}:#{entry[:body]}"
        next if seen[key]

        seen[key] = true
        rows << entry
      end
    end

    # DmSegMobileReply { repeated DanmakuElem elems = 1; }
    # DanmakuElem 在 wire 上只取需要的字段，避免为一个接口引入 protobuf 依赖。
    def self.parse_segment(data)
      return [] if data.blank?

      entries = []
      each_field(data.b) do |field, wire, value|
        next unless field == 1 && wire == 2

        entry = parse_segment_entry(value)
        entries << entry if entry
      end
      entries
    rescue StandardError => e
      Rails.logger.warn("[video-room] invalid bilibili danmaku segment: #{e.message}")
      []
    end

    def self.parse_segment_entry(data)
      fields = {}
      each_field(data) { |field, wire, value| fields[field] = value if wire == 0 || wire == 2 }

      body = fields[7].to_s.force_encoding(Encoding::UTF_8).scrub("").strip
      return nil if body.empty?

      {
        at_ms: fields[2].to_i,
        style: style_for(fields[3].to_i),
        color: color_for(fields[5].to_i),
        ctime: fields[8].to_i,
        user_hash: fields[6].to_s,
        dmid: (fields[12].presence || fields[1]).to_s,
        body: body[0, 200],
      }
    end

    def self.each_field(data)
      bytes = data.b
      index = 0
      while index < bytes.bytesize
        key, index = read_varint(bytes, index)
        field = key >> 3
        wire = key & 7
        case wire
        when 0
          value, index = read_varint(bytes, index)
        when 1
          value = bytes.byteslice(index, 8)
          index += 8
        when 2
          length, index = read_varint(bytes, index)
          value = bytes.byteslice(index, length)
          index += length
        when 5
          value = bytes.byteslice(index, 4)
          index += 4
        else
          raise ArgumentError, "unsupported protobuf wire type #{wire}"
        end
        yield field, wire, value
      end
    end

    def self.read_varint(bytes, index)
      value = 0
      shift = 0
      loop do
        byte = bytes.getbyte(index)
        raise ArgumentError, "truncated protobuf varint" if byte.nil? || shift > 63

        index += 1
        value |= (byte & 0x7F) << shift
        return [value, index] if (byte & 0x80).zero?

        shift += 7
      end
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
      cookie = SiteSetting.video_room_bilibili_sessdata.to_s.strip
      if cookie.present?
        request["Cookie"] = cookie.start_with?("SESSDATA=") ? cookie : "SESSDATA=#{cookie}"
      end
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
