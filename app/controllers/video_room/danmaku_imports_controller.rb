# frozen_string_literal: true

require "securerandom"

module ::VideoRoom
  class DanmakuImportsController < ::ApplicationController
    requires_plugin VideoRoom::PLUGIN_NAME
    MAX_PAGE = 1_000

    before_action :ensure_enabled
    before_action :ensure_logged_in
    before_action :ensure_staff
    before_action :find_topic

    def create
      bvid = params[:bv].to_s.strip
      unless bvid.match?(/\ABV[0-9A-Za-z]{9,11}\z/)
        return invalid(I18n.t("video_room.import.bad_bv"))
      end
      video_index = integer_param(:video_index, default: 0)
      offset_ms = integer_param(:offset_ms, default: 0)
      page = integer_param(:page, default: 1)
      return invalid(I18n.t("video_room.import.bad_video_index")) if video_index.nil?
      if offset_ms.nil? || offset_ms.abs > VideoBounds::MAX_AT_MS
        return invalid(I18n.t("video_room.import.bad_offset"))
      end
      if page.nil? || page < 1 || page > MAX_PAGE
        return invalid(I18n.t("video_room.import.bad_page"))
      end
      unless VideoBounds.valid_index?(@topic, video_index)
        return invalid(I18n.t("video_room.import.bad_video_index"))
      end
      rate_limit!
      return if performed?

      token = SecureRandom.hex(16)
      DanmakuImportStatus.start(
        token,
        topic_id: @topic.id,
        user_id: current_user.id,
        video_index: video_index,
        bvid: bvid,
      )
      Jobs.enqueue(
        :video_room_import_danmaku,
        token:,
        topic_id: @topic.id,
        user_id: current_user.id,
        bvid:,
        video_index:,
        offset_ms:,
        page:,
      )
      render json: {
               ok: true,
               queued: true,
               token:,
               message: I18n.t("video_room.import.queued"),
             },
             status: :accepted
    rescue StandardError => e
      DanmakuImportStatus.failed(token, "enqueue_failed") if defined?(token) && token.present?
      Rails.logger.warn("[video-room] import enqueue failed: #{e.class}: #{e.message}")
      render_json_error(I18n.t("video_room.import.failed"), status: 500)
    end

    def status
      data = DanmakuImportStatus.read(params[:token].to_s)
      if data.blank? || data["topic_id"].to_i != @topic.id ||
           data["user_id"].to_i != current_user.id
        return(
          render json: {
                   ok: false,
                   error: I18n.t("video_room.import.not_found"),
                 },
                 status: :not_found
        )
      end
      render json: data.merge("ok" => data["status"] != "failed")
    end

    private

    def ensure_enabled
      raise Discourse::NotFound unless SiteSetting.video_room_enabled
      raise Discourse::NotFound unless SiteSetting.video_room_danmaku_enabled
    end

    def invalid(message)
      render json: { ok: false, error: message }, status: :unprocessable_entity
    end

    def integer_param(name, default:)
      raw = params[name]
      raw.blank? ? default : Integer(raw, exception: false)
    end

    def rate_limit!
      RateLimiter.new(
        current_user,
        "video_room_danmaku_import",
        SiteSetting.video_room_danmaku_import_rate_limit,
        1.minute,
      ).performed!
    rescue RateLimiter::LimitExceeded
      render_json_error(I18n.t("video_room.import.too_many"), status: 429)
    end

    def find_topic
      @topic = Topic.find_by(id: params[:topic_id])
      raise Discourse::NotFound if @topic.nil?
      raise Discourse::InvalidAccess unless guardian.can_see?(@topic)
    end
  end
end
