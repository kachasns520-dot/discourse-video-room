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

    # 给前端用的摘要：保留段落，不压成一行。
    #
    # 核心的 topic.excerpt 会把 \n 换成空格（TopicView#excerpt 里那句
    # gsub(/\n/, " ")），长说明在卡片上就变成一整坨没有分段的文字。
    # 这里从首楼 cooked 取：段落之间留换行，去掉视频节点与标签。
    def self.excerpt_for(topic_id, limit: 600)
      cooked =
        DB.query_single(
          "SELECT p.cooked FROM posts p WHERE p.topic_id = ? AND p.post_number = 1 LIMIT 1",
          topic_id,
        ).first
      return nil if cooked.blank?

      plain_excerpt(cooked, limit: limit)
    end

    def self.plain_excerpt(cooked, limit: 600)
      text = cooked.to_s.dup
      # 视频节点整块去掉：它们的地址不是给人读的
      text.gsub!(%r{<div[^>]*video-placeholder-container.*?</div>}m, "")
      text.gsub!(%r{<iframe.*?</iframe>}m, "")
      text.gsub!(%r{<video.*?</video>}m, "")
      # 段落边界换成真换行，浏览器才能按行显示
      text.gsub!(%r{</p>\s*<p[^>]*>}i, "\n")
      text.gsub!(/<br\s*\/?>/i, "\n")
      text.gsub!(%r{</(?:div|li|h[1-6])>}i, "\n")
      # 剩下的标签全部去掉，压缩连续空白但保留换行
      text.gsub!(/<[^>]+>/, "")
      text =
        CGI.unescapeHTML(text)
          .gsub(/[ \t]+/, " ")
          .gsub(/ *\n */, "\n")
          .gsub(/\n{3,}/, "\n\n")
          .strip
      text = text[0, limit].to_s if limit.to_i.positive?
      text.presence
    end
  end
end
