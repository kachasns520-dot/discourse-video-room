# frozen_string_literal: true

module ::VideoRoom
  # 站内视频的时长回传。
  #
  # 为什么不在服务端算：<video> 的真实时长只有浏览器加载 metadata 后才知道，
  # 服务端解析 HTML 拿不到。所以由前端在 loadedmetadata 时回传一次，
  # 落库后列表卡片与合集抽屉都能直接用。
  #
  # 只接受站内视频（source_kind = "file"）：
  # YouTube / B 站是跨域 iframe，前端读不到时长，回传上来的一定是错的。
  class TopicMetaController < ::ApplicationController
    requires_plugin VideoRoom::PLUGIN_NAME

    before_action :ensure_enabled
    before_action :find_topic
    before_action :check_visible
    before_action :ensure_can_report
    before_action :validate_duration

    def update
      meta = TopicMeta.find_or_initialize_by(topic_id: @topic.id)

      # 只写时长，不动封面与来源（那些是服务端解析出来的）
      meta.duration_ms = @duration_ms
      meta.save!

      render json: { duration_seconds: meta.duration_seconds }
    end

    private

    def ensure_enabled
      raise Discourse::NotFound unless SiteSetting.video_room_enabled
    end

    def find_topic
      @topic = Topic.find_by(id: params[:topic_id])
      raise Discourse::NotFound if @topic.nil?
    end

    def check_visible
      raise Discourse::NotFound unless guardian.can_see?(@topic)
    end

    # 时长回传只服务看视频的人：要求登录、且能看这帖。
    # 用 current_user 直接判，不用 ensure_logged_in —— 后者在
    # ApplicationController 上对匿名用户不拦，实测匿名提交返回 200。
    def ensure_can_report
      raise Discourse::NotLoggedIn if current_user.nil?
      raise Discourse::InvalidAccess unless guardian.can_see?(@topic)
    end

    def validate_duration
      seconds = params[:duration_seconds].to_f
      # 0 或 NaN 是「还没加载完」，不落库；上限 24 小时挡住明显的脏值
      if !seconds.finite? || seconds <= 0 || seconds > 86_400
        raise Discourse::InvalidParameters.new(:duration_seconds)
      end
      @duration_ms = (seconds * 1000).round
    end
  end
end
