# frozen_string_literal: true

module ::VideoRoom
  class DanmakuSyncController < ::ApplicationController
    MAX_PAGE = 1_000

    requires_plugin VideoRoom::PLUGIN_NAME
    before_action :ensure_enabled
    before_action :ensure_logged_in
    before_action :ensure_staff
    before_action :find_topic

    def show
      render json: { ok: true, subscription: payload(find_subscription) }
    end

    def enable
      unless ::VideoRoom::VideoBounds.valid_index?(@topic, video_index)
        return invalid("video_room.import.bad_video_index")
      end

      episode = ::VideoRoom::VideoBounds.episode_for(@topic, video_index)
      existing = find_subscription
      bvid = (params[:bvid].presence || params[:bv].presence).to_s.strip
      bvid = existing.bvid.to_s if bvid.blank? && existing
      bvid = episode.video_id.to_s if bvid.blank? && episode&.kind == "bilibili"
      return invalid("video_room.import.missing_bv") if bvid.blank?
      unless bvid.match?(::VideoRoom::DanmakuSyncSubscription::BVID_PATTERN)
        return invalid("video_room.import.bad_bv")
      end

      page = integer_param(:page, default: existing&.page || 1)
      return invalid("video_room.import.bad_page") unless page&.between?(1, MAX_PAGE)

      offset_ms = integer_param(:offset_ms, default: existing&.offset_ms || 0)
      if offset_ms.nil? || offset_ms.abs > ::VideoRoom::VideoBounds::MAX_AT_MS
        return invalid("video_room.import.bad_offset")
      end

      subscription = nil
      ::VideoRoom::DanmakuSyncSubscription.transaction do
        subscription = find_or_build_subscription(episode, bvid:, page:, offset_ms:)
        subscription.assign_attributes(
          enabled: true,
          disabled_reason: nil,
          next_sync_at: Time.zone.now,
          error_count: 0,
        )
        subscription.save!
      end
      render json: { ok: true, subscription: payload(subscription) }
    rescue ActiveRecord::RecordNotUnique
      invalid("video_room.import.failed")
    end

    def disable
      subscription = find_subscription
      return render json: { ok: true, subscription: nil } if subscription.nil?
      subscription.update!(enabled: false, next_sync_at: nil, disabled_reason: "manual")
      render json: { ok: true, subscription: payload(subscription) }
    end

    def run
      subscription = find_subscription
      if subscription.nil?
        return(
          render json: { ok: false, error: I18n.t("video_room.sync.not_found") }, status: :not_found
        )
      end
      subscription.update_columns(next_sync_at: Time.zone.now, updated_at: Time.zone.now)
      ::Jobs.enqueue(:video_room_sync_danmaku, subscription_id: subscription.id)
      render json: {
               ok: true,
               queued: true,
               subscription: payload(subscription),
             },
             status: :accepted
    end

    private

    def ensure_enabled
      unless SiteSetting.video_room_enabled && SiteSetting.video_room_danmaku_enabled
        raise Discourse::NotFound
      end
    end

    def find_topic
      @topic = ::Topic.find_by(id: params[:topic_id])
      raise Discourse::NotFound if @topic.nil?
      raise Discourse::InvalidAccess unless guardian.can_see?(@topic)
    end

    def video_index
      @video_index ||= params[:video_index].to_i
    end

    def find_subscription
      ::VideoRoom::DanmakuSyncSubscription.find_by(topic_id: @topic.id, video_index:)
    end

    # 一个目标集只允许一条订阅。BV 和 page 是弹幕来源，video_index 是写入位置；
    # 两者不再要求属于同一个平台。
    def find_or_build_subscription(episode, bvid:, page:, offset_ms:)
      subscription =
        ::VideoRoom::DanmakuSyncSubscription.find_or_initialize_by(
          topic_id: @topic.id,
          video_index:,
        )
      conflicting =
        ::VideoRoom::DanmakuSyncSubscription
          .where(topic_id: @topic.id, bvid:, page:)
          .where.not(id: subscription.id)
          .first

      ::VideoRoom::DanmakuSyncSubscription.transaction do
        conflicting&.destroy!
        subscription.assign_attributes(bvid:, page:, offset_ms:, episode_id: episode&.id)
        subscription.created_by_id ||= current_user.id
      end
      subscription
    end

    def integer_param(name, default:)
      raw = params[name]
      return default if raw.blank?
      Integer(raw, exception: false)
    end

    def payload(subscription)
      return nil if subscription.nil?
      {
        topic_id: subscription.topic_id,
        video_index: subscription.video_index,
        bvid: subscription.bvid,
        page: subscription.page,
        offset_ms: subscription.offset_ms,
        enabled: subscription.enabled,
        next_sync_at: subscription.next_sync_at&.iso8601,
        last_synced_at: subscription.last_synced_at&.iso8601,
        last_new_count: subscription.last_new_count,
        consecutive_empty_runs: subscription.consecutive_empty_runs,
        last_error: subscription.last_error,
        disabled_reason: subscription.disabled_reason,
      }
    end

    def invalid(key)
      render json: { ok: false, error: I18n.t(key) }, status: :unprocessable_entity
    end
  end
end
