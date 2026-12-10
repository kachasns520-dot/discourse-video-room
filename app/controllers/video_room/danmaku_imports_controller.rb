# frozen_string_literal: true

module ::VideoRoom
  # 把 B 站一集的弹幕导进「这一帖的第几集」。
  #
  # 只给管理员用：入口在前台帖子页，但权限在服务端判，不靠前端藏按钮。
  # 导入的弹幕记在操作人名下（表要求 user_id），并按 (时间, 内容) 去重。
  class DanmakuImportsController < ::ApplicationController
    requires_plugin VideoRoom::PLUGIN_NAME

    before_action :ensure_logged_in
    before_action :ensure_staff
    before_action :find_topic

    def create
      bvid = params.require(:bv).to_s.strip
      if !bvid.match?(/\ABV[0-9A-Za-z]{9,11}\z/)
        return render json: { ok: false, error: I18n.t("video_room.import.bad_bv") }, status: 422
      end

      video_index = params[:video_index].to_i
      offset_ms = params[:offset_ms].to_i
      page = params[:page].presence&.to_i || 1

      result = BilibiliDanmaku.fetch(bvid, page: page)
      entries = result[:entries]
      if entries.blank?
        return render json: { ok: false, error: I18n.t("video_room.import.empty") }, status: 422
      end

      rows = entries.filter_map do |row|
        at_ms = row[:at_ms] + offset_ms
        next if at_ms.negative?

        row.merge(at_ms: at_ms)
      end

      existing =
        Danmaku
          .where(topic_id: @topic.id, video_index: video_index)
          .pluck(:at_ms, :body)
          .to_set
      rows = rows.reject { |row| existing.include?([row[:at_ms], row[:body]]) }

      now = Time.zone.now
      records =
        rows.map do |row|
          {
            topic_id: @topic.id,
            video_index: video_index,
            user_id: current_user.id,
            body: row[:body],
            at_ms: row[:at_ms],
            style: row[:style],
            color: row[:color],
            pending_review: false,
            created_at: now,
            updated_at: now,
          }
        end

      Danmaku.insert_all(records) if records.present?

      render json: {
               ok: true,
               imported: records.size,
               skipped: entries.size - records.size,
               cid: result[:cid],
               part: result[:part],
               bilibili_duration: result[:duration],
               total: Danmaku.where(topic_id: @topic.id, video_index: video_index).count,
             }
    end

    private

    def find_topic
      @topic = Topic.find_by(id: params[:topic_id])
      raise Discourse::NotFound if @topic.nil?
      raise Discourse::InvalidAccess if !guardian.can_see?(@topic)
    end
  end
end
