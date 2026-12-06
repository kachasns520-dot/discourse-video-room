# frozen_string_literal: true

module Onebox::Engine
  class VideoRoomHlsOnebox
    include Onebox::Engine

    def self.priority
      50
    end

    def self.===(uri)
      SiteSetting.video_room_enabled && uri.is_a?(URI) && uri.path.match?(/\.m3u8\z/i) &&
        VideoRoom::VideoHosts.allowed?(uri.to_s)
    end

    def to_html
      src = Onebox::Helpers.normalize_url_for_output(@url)
      <<~HTML
        <div class="onebox video-onebox video-room-hls">
          <video controls playsinline preload="none">
            <source src="#{src}" type="application/vnd.apple.mpegurl">
            <a href="#{src}">#{CGI.escapeHTML(@url)}</a>
          </video>
        </div>
      HTML
    end
  end
end
