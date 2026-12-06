# frozen_string_literal: true

module ::VideoRoom
  # 整屏视频房间的 HTML 入口。
  #
  # 直接访问 /video-room 时由这里返回 application 布局，Ember 才起得来；
  # 具体渲染交给前端路由 video-room。这里不需要自己的视图。
  class RoomController < ::ApplicationController
    requires_plugin VideoRoom::PLUGIN_NAME

    def index
      raise Discourse::NotFound unless SiteSetting.video_room_enabled

      raise ApplicationController::RenderEmpty
    end
  end
end
