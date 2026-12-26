# frozen_string_literal: true

class AddDanmakuSync < ActiveRecord::Migration[8.0]
  def up
    unless table_exists?(:video_room_danmaku_sync_subscriptions)
      create_table :video_room_danmaku_sync_subscriptions do |t|
        t.integer :topic_id, null: false
        t.bigint :episode_id
        t.integer :video_index, null: false, default: 0
        t.string :bvid, null: false
        t.integer :page, null: false, default: 1
        t.boolean :enabled, null: false, default: false
        t.datetime :next_sync_at
        t.datetime :last_attempt_at
        t.datetime :last_synced_at
        t.integer :last_new_count, null: false, default: 0
        t.integer :consecutive_empty_runs, null: false, default: 0
        t.integer :error_count, null: false, default: 0
        t.string :last_error
        t.integer :last_http_status
        t.string :disabled_reason
        t.integer :created_by_id
        t.integer :lock_version, null: false, default: 0
        t.timestamps
      end
      add_index :video_room_danmaku_sync_subscriptions,
                %i[topic_id bvid page],
                unique: true,
                name: "idx_vr_danmaku_sync_identity"
      add_index :video_room_danmaku_sync_subscriptions,
                %i[enabled next_sync_at],
                name: "idx_vr_danmaku_sync_due"
      add_index :video_room_danmaku_sync_subscriptions,
                %i[topic_id video_index],
                name: "idx_vr_danmaku_sync_position"
    end

    unless table_exists?(:video_room_danmaku_sync_runs)
      create_table :video_room_danmaku_sync_runs do |t|
        t.bigint :subscription_id, null: false
        t.string :status, null: false
        t.integer :fetched_count, null: false, default: 0
        t.integer :inserted_count, null: false, default: 0
        t.integer :duplicate_count, null: false, default: 0
        t.integer :http_status
        t.string :error_class
        t.text :error_message
        t.datetime :started_at, null: false
        t.datetime :finished_at
        t.timestamps
      end
      add_index :video_room_danmaku_sync_runs,
                %i[subscription_id created_at],
                name: "idx_vr_danmaku_sync_runs_subscription"
    end

    unless column_exists?(:video_room_danmakus, :source_kind)
      add_column :video_room_danmakus, :source_kind, :string
    end
    unless column_exists?(:video_room_danmakus, :source_video_id)
      add_column :video_room_danmakus, :source_video_id, :string
    end
    unless column_exists?(:video_room_danmakus, :source_page)
      add_column :video_room_danmakus, :source_page, :integer
    end
    unless column_exists?(:video_room_danmakus, :source_uid)
      add_column :video_room_danmakus, :source_uid, :string
    end
    unless column_exists?(:video_room_danmakus, :source_user_hash)
      add_column :video_room_danmakus, :source_user_hash, :string
    end
    unless column_exists?(:video_room_danmakus, :source_fingerprint)
      add_column :video_room_danmakus, :source_fingerprint, :string
    end

    execute <<~SQL
      DELETE FROM video_room_danmakus a
      USING video_room_danmakus b
      WHERE a.id > b.id AND a.topic_id = b.topic_id AND a.video_index = b.video_index
        AND a.at_ms = b.at_ms AND a.body = b.body
        AND a.style = b.style AND a.color = b.color
        AND a.source_kind IS NOT DISTINCT FROM b.source_kind
        AND a.source_video_id IS NOT DISTINCT FROM b.source_video_id
    SQL

    execute <<~SQL
      UPDATE video_room_danmakus
      SET source_uid = 'legacy:' || md5(topic_id::text || ':' || video_index::text || ':' || at_ms::text || ':' || body)
      WHERE source_uid IS NULL
    SQL

    unless index_exists?(:video_room_danmakus, name: "idx_vr_danmaku_source_uid")
      add_index :video_room_danmakus,
                %i[topic_id source_video_id source_uid],
                unique: true,
                where: "source_uid IS NOT NULL",
                name: "idx_vr_danmaku_source_uid"
    end
  end

  def down
    if index_exists?(:video_room_danmakus, name: "idx_vr_danmaku_source_uid")
      remove_index :video_room_danmakus, name: "idx_vr_danmaku_source_uid"
    end
    %i[
      source_fingerprint
      source_user_hash
      source_uid
      source_page
      source_video_id
      source_kind
    ].each do |column|
      remove_column :video_room_danmakus, column if column_exists?(:video_room_danmakus, column)
    end
    drop_table :video_room_danmaku_sync_runs if table_exists?(:video_room_danmaku_sync_runs)
    if table_exists?(:video_room_danmaku_sync_subscriptions)
      drop_table :video_room_danmaku_sync_subscriptions
    end
  end
end
