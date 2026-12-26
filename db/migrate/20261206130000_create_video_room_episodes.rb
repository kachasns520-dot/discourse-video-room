# frozen_string_literal: true

# 视频帖的每一集。
#
# 为什么需要单独一张表：一个合集帖有 5-34 集，每集有自己的标题、
# 封面、时长、平台 id。这些塞进一个 JSON 列里查不了、改不了、也不能
# 按集做索引（旧插件 kpann-video-page 就是这么干的，存在 topic_custom_fields
# 的一个 JSON 里）。这里按集展开成行。
#
# 数据来源：帖子烘焙时解析首楼 HTML 得到 id 与顺序，标题与封面从平台接口补。
class CreateVideoRoomEpisodes < ActiveRecord::Migration[8.0]
  def change
    unless table_exists?(:video_room_episodes)
      create_table :video_room_episodes do |t|
        t.integer :topic_id, null: false
        # 第几集，从 0 开始，跟首楼里出现的顺序一致
        t.integer :position, null: false
        # youtube / bilibili / file
        t.string :kind, null: false
        # YouTube videoId 或 B 站 BV 号 / av 号；站内文件为 null
        t.string :video_id
        t.string :title
        t.string :cover_url
        t.bigint :duration_ms

        t.timestamps
      end
    end

    # 一帖一集只有一行；按帖查是唯一的热路径
    unless index_exists?(:video_room_episodes, %i[topic_id position], unique: true)
      add_index :video_room_episodes, %i[topic_id position], unique: true
    end
  end
end
