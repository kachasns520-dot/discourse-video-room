# frozen_string_literal: true

# 视频帖的封面与时长。
#
# 为什么不继续用 topic_custom_fields：那是别的插件（kpann-video-page）写的，
# 关掉它之后没人写、也没人序列化。数据跟着别人的生命周期走，长期一定会断。
# 官方 discourse-solved 也是同一条路：原来用 topic_custom_fields，
# 后来专门迁到 discourse_solved_solved_topics 自建表
# （db/migrate/20250318024824_create_discourse_solved_solved_topics.rb）。
#
# 表设计：
#   topic_id     一个视频帖一行，唯一索引保证不会重复
#   cover_url    封面地址（站内相对路径或外站绝对地址）
#   duration_ms  时长（毫秒）。站内视频只有前端加载后才知道，由前端回传
#   source_kind  youtube / bilibili / file，便于以后按平台统计
#   source_url   封面是从哪个视频地址算出来的；地址变了就重算
#   parsed_at    最后一次解析时间。为空表示还没解析过
class CreateVideoRoomTopicMeta < ActiveRecord::Migration[8.0]
  def change
    unless table_exists?(:video_room_topic_meta)
      create_table :video_room_topic_meta do |t|
        t.integer :topic_id, null: false
        t.string :cover_url
        t.bigint :duration_ms
        t.string :source_kind
        t.string :source_url
        t.datetime :parsed_at

        t.timestamps
      end
    end

    unless index_exists?(:video_room_topic_meta, :topic_id, unique: true)
      add_index :video_room_topic_meta, :topic_id, unique: true
    end
  end
end
