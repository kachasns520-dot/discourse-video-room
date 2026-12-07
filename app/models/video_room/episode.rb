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
    def cover_missing?
      return false if cover_url.present?
      return false unless kind == "bilibili"

      video_id.present?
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
      topic =
        topic_or_id.is_a?(::Topic) ? topic_or_id : ::Topic.find_by(id: topic_or_id)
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