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
    def self.payloads_for(topic_id)
      where(topic_id: topic_id).order(:position).map(&:payload)
    end
  end
end
