# frozen_string_literal: true

require "digest"

module ::VideoRoom
  class DanmakuImporter
    BATCH_SIZE = 500
    UNIQUE_INDEX = "idx_vr_danmaku_source_uid"
    Result = Struct.new(:fetched, :inserted, :cid, :part, :duration, keyword_init: true)

    def self.call(topic:, video_index:, bvid:, page:, offset_ms:, user:, data:)
      new(topic:, video_index:, bvid:, page:, offset_ms:, user:, data:).call
    end

    def initialize(topic:, video_index:, bvid:, page:, offset_ms:, user:, data:)
      @topic = topic
      @video_index = video_index.to_i
      @bvid = bvid.to_s
      @page = page.to_i
      @offset_ms = offset_ms.to_i
      @user = user
      @data = data
    end

    def call
      entries = Array(@data[:entries])
      max_at_ms = ::VideoRoom::VideoBounds.max_at_ms(@topic, @video_index)
      rows = entries.filter_map { |entry| row_for(entry, max_at_ms) }.uniq { |row| row[:source_uid] }
      inserted = 0
      rows.each_slice(BATCH_SIZE) do |batch|
        ::VideoRoom::Danmaku.transaction do
          adopt_legacy_rows(batch)
          # 用 upsert：同一批弹幕再导一次时更新样式/颜色/时间，而不是整条跳过。
          # 这样改过解析规则后，重导就能把历史行修正回来。
          result = ::VideoRoom::Danmaku.upsert_all(batch, unique_by: UNIQUE_INDEX, returning: %w[id])
          inserted += result.length
        end
      end
      Result.new(fetched: entries.size, inserted: inserted, cid: @data[:cid], part: @data[:part], duration: @data[:duration])
    end

    private

    def row_for(entry, max_at_ms)
      at_ms = entry[:at_ms].to_i + @offset_ms
      return if at_ms.negative? || at_ms > max_at_ms
      body = entry[:body].to_s.strip[0, ::VideoRoom::Danmaku::SIZE_LIMIT]
      return if body.blank?
      dmid = entry[:dmid].to_s.strip
      uid = dmid.present? ? "bilibili:#{dmid}" : "legacy:#{Digest::SHA256.hexdigest([@bvid, @page, at_ms, entry[:style], entry[:color], body].join('|'))}"
      {
        topic_id: @topic.id, video_index: @video_index, user_id: @user.id,
        body: body, at_ms: at_ms,
        # 导入的是 B 站已有弹幕：样式是 0/1/2 的整数、颜色是任意 #rrggbb。
        # 这里不能再走站内发弹幕那套「按名字查表 / 调色板白名单」，
        # 否则顶部固定会被当成滚动、彩色会被压成白色。
        style: import_style(entry[:style]),
        color: import_color(entry[:color]),
        pending_review: false, source_kind: "bilibili", source_video_id: @bvid,
        source_page: @page, source_uid: uid, source_user_hash: entry[:user_hash].presence,
        source_fingerprint: Digest::SHA256.hexdigest([at_ms, body].join('|')),
        created_at: Time.zone.now, updated_at: Time.zone.now,
      }
    end

    def import_style(value)
      index = value.to_i
      index.between?(0, ::VideoRoom::Danmaku::STYLE_NAMES.length - 1) ? index : 0
    end

    def import_color(value)
      color = value.to_s.strip.downcase
      color.match?(/\A#[0-9a-f]{6}\z/) ? color : ::VideoRoom::Danmaku::FREE_COLOR
    end

    def adopt_legacy_rows(batch)
      batch.each do |row|
        next if row[:source_uid].to_s.start_with?("legacy:")
        ::VideoRoom::Danmaku
          .where(topic_id: @topic.id, video_index: @video_index, at_ms: row[:at_ms], body: row[:body], style: row[:style], color: row[:color])
          .where("source_uid LIKE 'legacy:%'")
          .limit(1)
          .update_all(source_uid: row[:source_uid], source_kind: "bilibili", source_video_id: @bvid, source_page: @page, source_fingerprint: row[:source_fingerprint], updated_at: Time.zone.now)
      rescue ActiveRecord::RecordNotUnique
        # Another writer already promoted it; the unique index will skip the insert.
      end
    end
  end
end
