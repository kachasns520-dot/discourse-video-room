# frozen_string_literal: true

class CreateVideoRoomDanmaku < ActiveRecord::Migration[8.0]
  def change
    unless table_exists?(:video_room_danmakus)
      create_table :video_room_danmakus do |t|
        t.integer :topic_id, null: false
        t.integer :video_index, null: false, default: 0
        t.integer :user_id, null: false
        t.string :body, null: false, limit: 200
        # 播放进度，毫秒。整数存，避免浮点比较抖动。
        t.integer :at_ms, null: false, default: 0
        # 0 滚动 / 1 顶部 / 2 底部
        t.integer :style, null: false, default: 0
        t.string :color, null: false, limit: 7, default: "#ffffff"
        t.datetime :deleted_at

        t.timestamps
      end
    end

    unless index_exists?(:video_room_danmakus, name: "idx_video_room_danmaku_lookup")
      add_index :video_room_danmakus,
                %i[topic_id video_index at_ms],
                name: "idx_video_room_danmaku_lookup"
    end
    add_index :video_room_danmakus, :user_id unless index_exists?(:video_room_danmakus, :user_id)
  end
end
