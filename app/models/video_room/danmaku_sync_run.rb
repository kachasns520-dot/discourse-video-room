# frozen_string_literal: true

module ::VideoRoom
  class DanmakuSyncRun < ActiveRecord::Base
    self.table_name = "video_room_danmaku_sync_runs"
    belongs_to :subscription, class_name: "VideoRoom::DanmakuSyncSubscription"
  end
end
