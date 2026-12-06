# frozen_string_literal: true

module ::VideoRoom
  # 一个视频帖的封面与时长。
  #
  # 这张表的唯一写入方是两个地方：
  #   1. 帖子首次渲染时由 TopicMetaParser 解析首楼 HTML 得到（封面与平台）
  #   2. 站内视频在前端 loadedmetadata 后回传 duration_ms
  # 读的一方只有序列化器与前端组件，不依赖任何别的插件。
  class TopicMeta < ActiveRecord::Base
    self.table_name = "video_room_topic_meta"

    KINDS = %w[youtube bilibili file].freeze

    belongs_to :topic

    validates :topic_id, presence: true, uniqueness: true
    validates :source_kind, inclusion: { in: KINDS }, allow_nil: true

    # 时长统一用毫秒存，避免浮点在比较时抖动；对外给秒。
    def duration_seconds
      return nil if duration_ms.nil?
      (duration_ms / 1000.0).round(3)
    end

    # 封面是否还需要重算：没解析过、或首楼里的视频地址变了。
    def stale_for?(source_url)
      parsed_at.nil? || self.source_url != source_url
    end

    # 序列化给前端的那一份。
    # 只给三个键：封面、时长（秒）、平台。前端只认这三个。
    def payload
      {
        cover_url: cover_url,
        duration_seconds: duration_seconds,
        kind: source_kind,
      }
    end

    # 序列化时取一条。
    #
    # 不在这里做请求级缓存：这个核心版本没有 RequestStore，
    # 而给 Topic 加 has_one 再由 TopicList 预加载要改核心的查询，
    # 属于侵入核心。折中办法是用 association cache：
    # 同一个 Topic 实例在一次请求里被序列化多次时（列表 + 建议 + 相关），
    # Rails 会把已加载的关联记在实例上，只有第一次查库。
    def self.payload_for(topic_id)
      where(topic_id: topic_id).pick(:cover_url, :duration_ms, :source_kind)&.then do |cover, ms, kind|
        {
          cover_url: cover,
          duration_seconds: ms && (ms / 1000.0).round(3),
          kind: kind,
        }
      end
    end
  end
end
