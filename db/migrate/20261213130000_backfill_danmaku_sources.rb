# frozen_string_literal: true

class BackfillDanmakuSources < ActiveRecord::Migration[8.0]
  def up
    unless table_exists?(:video_room_episodes) &&
             column_exists?(:video_room_danmakus, :source_video_id)
      return
    end

    execute <<~SQL
      UPDATE video_room_danmakus d
      SET source_kind = 'bilibili', source_video_id = e.video_id
      FROM video_room_episodes e
      WHERE e.topic_id = d.topic_id
        AND e.position = d.video_index
        AND e.kind = 'bilibili'
        AND e.video_id IS NOT NULL
        AND d.source_kind IS NULL
    SQL
  end

  def down
    # Data backfill only; do not erase provenance on rollback.
  end
end
