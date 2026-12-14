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
          result = ::VideoRoom::Danmaku.insert_all(batch, unique_by: UNIQUE_INDEX, returning: %w[id])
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
        style: ::VideoRoom::Danmaku.normalize_style(entry[:style]),
        color: ::VideoRoom::Danmaku.normalize_color(entry[:color], allow_color: true),
        pending_review: false, source_kind: "bilibili", source_video_id: @bvid,
        source_page: @page, source_uid: uid, source_user_hash: entry[:user_hash].presence,
        source_fingerprint: Digest::SHA256.hexdigest([at_ms, body].join('|')),
        created_at: Time.zone.now, updated_at: Time.zone.now,
      }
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
