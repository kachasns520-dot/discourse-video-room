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
      { cover_url: cover_url, duration_seconds: duration_seconds, kind: source_kind }
    end

    # 这一帖是不是视频分类里的（含子分类）。
    #
    # 序列化时用它决定要不要带分集：别的分类不该跟着多一段 JSON。
    # 站点设置里两个分类都可能配（视频分类 + 允许发弹幕的分类）。
    def self.video_category?(category_id)
      return false if category_id.nil?

      id = category_id.to_i
      configured =
        [
          SiteSetting.video_room_category.to_s,
          SiteSetting.video_room_danmaku_categories.to_s,
        ].flat_map { |value| value.split("|") }.reject(&:blank?).map(&:to_i)
      return false if configured.empty?
      return true if configured.include?(id)

      parent_id = ::Category.where(id: id).pick(:parent_category_id)
      parent_id.present? && configured.include?(parent_id)
    end

    # 序列化时取一条。
    #
    # 不在这里做请求级缓存：这个核心版本没有 RequestStore，
    # 而给 Topic 加 has_one 再由 TopicList 预加载要改核心的查询，
    # 属于侵入核心。折中办法是用 association cache：
    # 同一个 Topic 实例在一次请求里被序列化多次时（列表 + 建议 + 相关），
    # Rails 会把已加载的关联记在实例上，只有第一次查库。
    def self.payload_for(topic_id)
      where(topic_id: topic_id)
        .pick(:cover_url, :duration_ms, :source_kind)
        &.then do |cover, ms, kind|
          { cover_url: cover, duration_seconds: ms && (ms / 1000.0).round(3), kind: kind }
        end
    end

    # 「更多视频」与详情面板要显示的正文：首楼完整的 cooked。
    #
    # 为什么不是摘要：
    #   核心的 topic.excerpt 会把换行压成空格，再把全文截到 255 字；
    #   上一版这里自己截到 600 字。两种截断都会让「更多视频」看到的
    #   内容与视频内页主帖不一致 —— 而要求是两边完全一致。
    # 文字内容不做任何裁剪：cooked 是核心烘焙并净化过的 HTML，
    # 段落、图片、链接、列表都跟内页一样；只剥掉下面这些视频页重复的媒体节点。
    #
    # 视频页里重复的媒体节点：播放器本体、onebox 卡片、bilibili-onebox 占位卡、
    # 只有一条视频地址的段落。CSS 藏了它们，但 display:none 仍会让浏览器
    # 加载 iframe / 封面图，所以在序列化这一层直接剥掉。
    MEDIA_SELECTORS = %w[
      iframe
      video
      .video-placeholder-container
      .youtube-onebox
      .lazy-video-container
      .lazy-video-wrapper
      .video-container
      .video-onebox
      .bilibili-onebox
      .bilibili-onebox-placeholder
      .kpv-source-line
    ].join(", ").freeze

    # 传的是首楼 Post（preload 过的对象），拿不到就退回按 topic 查一次。
    def self.body_for(post_or_topic)
      cooked = post_cooked(post_or_topic)
      return nil if cooked.blank?

      fragment = Nokogiri::HTML5.fragment(cooked)
      fragment.css(MEDIA_SELECTORS).each(&:remove)
      fragment.to_html
    end

    def self.post_cooked(post_or_topic)
      return nil if post_or_topic.nil?

      if post_or_topic.is_a?(::Post)
        post_or_topic.cooked
      elsif post_or_topic.is_a?(::Topic)
        post_or_topic.first_post&.cooked ||
          DB.query_single(
            "SELECT cooked FROM posts WHERE topic_id = ? AND post_number = 1 LIMIT 1",
            post_or_topic.id,
          ).first
      end
    end
  end
end
# == Schema Information
#
# Table name: video_room_topic_meta
#
#  id          :bigint           not null, primary key
#  cover_url   :string
#  duration_ms :bigint
#  parsed_at   :datetime
#  source_kind :string
#  source_url  :string
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  topic_id    :integer          not null
#
# Indexes
#
#  index_video_room_topic_meta_on_topic_id  (topic_id) UNIQUE
#
