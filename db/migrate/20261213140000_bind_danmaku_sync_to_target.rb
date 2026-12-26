# frozen_string_literal: true

class BindDanmakuSyncToTarget < ActiveRecord::Migration[8.0]
  def up
    unless column_exists?(:video_room_danmaku_sync_subscriptions, :offset_ms)
      add_column :video_room_danmaku_sync_subscriptions,
                 :offset_ms,
                 :integer,
                 null: false,
                 default: 0
    end

    # 一个目标集只保留一条订阅；旧数据如果同一集有多条，保留最新一条。
    execute <<~SQL
      DELETE FROM video_room_danmaku_sync_subscriptions a
      USING video_room_danmaku_sync_subscriptions b
      WHERE a.id < b.id
        AND a.topic_id = b.topic_id
        AND a.video_index = b.video_index
    SQL

    if index_exists?(:video_room_danmaku_sync_subscriptions, name: "idx_vr_danmaku_sync_position")
      remove_index :video_room_danmaku_sync_subscriptions, name: "idx_vr_danmaku_sync_position"
    end

    unless index_exists?(:video_room_danmaku_sync_subscriptions, name: "idx_vr_danmaku_sync_target")
      add_index :video_room_danmaku_sync_subscriptions,
                %i[topic_id video_index],
                unique: true,
                name: "idx_vr_danmaku_sync_target"
    end
  end

  def down
    if index_exists?(:video_room_danmaku_sync_subscriptions, name: "idx_vr_danmaku_sync_target")
      remove_index :video_room_danmaku_sync_subscriptions, name: "idx_vr_danmaku_sync_target"
    end

    unless index_exists?(
             :video_room_danmaku_sync_subscriptions,
             name: "idx_vr_danmaku_sync_position",
           )
      add_index :video_room_danmaku_sync_subscriptions,
                %i[topic_id video_index],
                name: "idx_vr_danmaku_sync_position"
    end

    if column_exists?(:video_room_danmaku_sync_subscriptions, :offset_ms)
      remove_column :video_room_danmaku_sync_subscriptions, :offset_ms
    end
  end
end
