# frozen_string_literal: true

module ::VideoRoom
  # 视频帖里的一集。
  #
  # 一个合集帖 = 多行。position 是首楼里的出现顺序，从 0 开始。
  # 标题与封面在平台接口能拿到时补上；拿不到就留空，前端显示序号。
  class Episode < ActiveRecord::Base
    self.table_name = "video_room_episodes"

    KINDS = %w[youtube bilibili file].freeze

    belongs_to :topic

    validates :topic_id, presence: true
    validates :position, presence: true
    validates :kind, inclusion: { in: KINDS }

    def duration_seconds
      return nil if duration_ms.nil?
      (duration_ms / 1000.0).round(3)
    end

    # 封面是否还需要去外站抓。
    #
    # 只有 B 站要抓：YouTube 的 hqdefault 是固定地址（解析时就写好），
    # 站内视频的 poster 就在正文里。已经有地址的一律不重抓。
    # 抓得到封面的平台都要算。以前只认 bilibili，
    # YouTube 合集（封面走 i.ytimg.com）永远不会被判为「缺」，
    # 于是整份合集一直没有封面。
    COVER_KINDS = %w[bilibili youtube].freeze

    def cover_missing?
      return false if COVER_KINDS.exclude?(kind)
      return false if video_id.blank?

      cover_url.blank? || !cover_file_present?
    end

    # 数据库里有地址不等于图还在。
    #
    # 上传给 UploadCreator 之后如果没挂到任何帖子上，Discourse 的清理任务
    # 会把它当孤儿删掉，只留下一条指向空文件的地址（表现为封面黑块）。
    # 所以判断「缺封面」必须看文件在不在，不能只看字段空不空。
    def cover_file_present?
      return false if cover_url.blank?
      return true if cover_url.start_with?("http")

      File.exist?(File.join(Rails.root, "public", cover_url))
    end

    # 序列化给前端的那一份。字段名与前端 videoSources 的结构对齐。
    def payload
      {
        kind: kind,
        video_id: video_id,
        title: title,
        cover: cover_url,
        duration_seconds: duration_seconds,
      }
    end

    # 一次取回一帖的全部集，按顺序。
    #
    # 表是烘焙时写的缓存。老帖子从没重烘焙过就是空的，这时按需补一次：
    # 否则接口永远返回 []，前端只能自己再从正文解析一遍（标题与封面就丢了）。
    def self.payloads_for(topic_or_id)
      topic = topic_or_id.is_a?(::Topic) ? topic_or_id : ::Topic.find_by(id: topic_or_id)
      return [] if topic.nil?

      rows = where(topic_id: topic.id).order(:position).to_a
      if rows.empty?
        ::VideoRoom::EpisodeSync.ensure!(topic)
        rows = where(topic_id: topic.id).order(:position).to_a
      end
      rows.map(&:payload)
    end
  end
end
# == Schema Information
#
# Table name: video_room_episodes
#
#  id          :bigint           not null, primary key
#  cover_url   :string
#  duration_ms :bigint
#  kind        :string           not null
#  position    :integer          not null
#  title       :string
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  topic_id    :integer          not null
#  video_id    :string
#
# Indexes
#
#  index_video_room_episodes_on_topic_id_and_position  (topic_id,position) UNIQUE
#
