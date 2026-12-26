# frozen_string_literal: true

# 命中「需要审核」词的弹幕先存成待审，不进公开列表，员工在 /review 里处理后再放行。
class AddPendingReviewToVideoRoomDanmaku < ActiveRecord::Migration[8.0]
  def change
    unless column_exists?(:video_room_danmakus, :pending_review)
      add_column :video_room_danmakus, :pending_review, :boolean, null: false, default: false
    end
    unless index_exists?(:video_room_danmakus, name: "idx_video_room_danmaku_pending")
      add_index :video_room_danmakus,
                %i[topic_id video_index pending_review],
                name: "idx_video_room_danmaku_pending"
    end
  end
end
