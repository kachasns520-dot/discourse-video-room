# frozen_string_literal: true

# name: discourse-video-room
# about: 视频房间：整屏播放页（桌面双栏 / 手机竖滑）与弹幕
# version: 0.4.0
# authors: kpann
# required_version: 2026.11.0-latest
# 写 2026.11.0-latest 而不是 2026.11.0：核心发布的版本串是 2026.11.0-latest.1，
# 按 Gem::Version 它小于 2026.11.0（预发布 < 正式版），写成 2026.11.0 会让这条线上的站
# 直接激活不了插件。更老的版本没有验证过，装之前请先在目标站上跑一遍 spec。

enabled_site_setting :video_room_enabled

register_asset "stylesheets/common/video-room.scss"
register_asset "stylesheets/common/video-room-immersive.scss"
register_asset "stylesheets/common/video-room-list-card.scss"

module ::VideoRoom
  PLUGIN_NAME = "discourse-video-room"
end

require_relative "lib/video_room/engine"

after_initialize do
  require_relative "lib/video_room/video_hosts"
  require_relative "lib/onebox/engine/video_room_hls_onebox"
  require_relative "app/models/video_room/danmaku"
  require_relative "app/models/reviewable_video_room_danmaku"
  require_relative "app/serializers/reviewable_video_room_danmaku_serializer"
  require_relative "app/services/video_room/create_danmaku"
  require_relative "app/services/video_room/delete_danmaku"
  require_relative "app/services/video_room/flag_danmaku"
  require_relative "app/controllers/video_room/room_controller"
  require_relative "app/controllers/video_room/danmaku_controller"
  require_relative "lib/video_room/permissions"

  # 举报进官方审核队列，员工在 /review 里用熟悉的那套界面处理。
  register_reviewable_type ReviewableVideoRoomDanmaku

  # 视频卡片要的封面与时长：值是别的插件（kpann-video-page）写进 custom_fields 的，
  # 关掉那个插件后序列化就断了，卡片会全部变成没有封面的空块。
  # 这里只把已有字段挂到接口上，不写库、不解析正文。
  # 只在视频分类的列表里带这两个字段，别的地方不多传。
  VIDEO_CATEGORY_ID = -> { SiteSetting.video_room_category.to_i }
  in_video_category =
    lambda do |object|
      topic = object.is_a?(Topic) ? object : object.topic
      category_id = VIDEO_CATEGORY_ID.call
      category_id.positive? && topic&.category_id == category_id && topic&.deleted_at.nil?
    end

  add_to_serializer(
    :topic_list_item,
    :kpann_cover_url,
    include_condition: -> { in_video_category.call(object) },
  ) { object.custom_fields["kpann_cover_url"] }

  add_to_serializer(
    :topic_list_item,
    :kpann_duration,
    include_condition: -> { in_video_category.call(object) },
  ) { object.custom_fields["kpann_duration"] }

  add_to_serializer(:topic_view, :kpann_cover_url) do
    object.topic.custom_fields["kpann_cover_url"]
  end

  add_to_serializer(:topic_view, :kpann_duration) do
    object.topic.custom_fields["kpann_duration"]
  end

  # 用户被彻底删除时，把他在弹幕里留下的内容一起软删。
  #
  # 匿名化不挂这里：核心的 UserAnonymizer 会把用户名换成 anonXXXX、内容原样保留，
  # 帖子、chat 消息都是这个行为。以前这里写过 update_all(user_id: nil)，
  # 而 user_id 是 NOT NULL，会在 UserAnonymizer 的事务里抛 NotNullViolation
  # 把整笔匿名化回滚掉；也写过读 user.id，但 :user_anonymized 是用关键字参数
  # 触发的（user:、opts:），block 收到的是 Hash，一样会炸。两条路都不通，所以不接管。
  on(:user_destroyed) { |user| VideoRoom::Danmaku.where(user_id: user.id).find_each(&:trash!) }

  # 帖子被彻底删除时，把它下面的弹幕一起清掉。
  #
  # 不挂的话这些行会一直留着：topic_id 指向一个不存在的帖子，
  # 按 topic_id 精确查询所以不会串到别的帖，但数据只增不减，没有任何回收路径。
  # 用 delete_all 而不是逐条 trash!：帖子都不存在了，软删没有意义。
  on(:topic_destroyed) do |topic|
    VideoRoom::Danmaku.where(topic_id: topic.id).delete_all
  rescue StandardError => e
    # 清理失败不能把删帖本身搞挂：反正是附属数据，记一笔就过。
    Rails.logger.warn(
      "[video-room] failed to clean danmaku for topic #{topic&.id}: #{e.class}: #{e.message}",
    )
  end

  # 播放地址已经变成播放器了，正文里不该再显示一遍原始链接。
  #
  # 在这里（官方 post_process_cooked 事件）给「整段只有一条视频地址」的段落打标记，
  # 而不是前端事后改 DOM：段落留在 cooked 里（可选中、可复制），视频页只不画这一行。
  # 带说明文字的段落一个字都不动。
  on(:post_process_cooked) do |doc, post|
    next if post.post_number != 1
    # 只在视频分类的帖子里打标记，别的分类的正文一个字都不碰
    category_ids =
      [
        SiteSetting.video_room_category.to_s,
        SiteSetting.video_room_danmaku_categories,
      ].flat_map { |value| value.to_s.split("|") }.reject(&:blank?).map(&:to_i)
    topic = post.topic
    next if topic.nil?
    if category_ids.exclude?(topic.category_id) &&
         category_ids.exclude?(topic.category&.parent_category_id)
      next
    end

    doc
      .css("p")
      .each do |paragraph|
        without_links = paragraph.dup
        without_links.css("a").remove
        remainder = without_links.text.to_s.strip

        pure_source =
          if paragraph.css("a[href]").any?
            remainder.blank? &&
              paragraph
                .css("a[href]")
                .map { |anchor| anchor["href"] }
                .all? { |href| VideoRoom::VideoHosts.video_source?(href) }
          else
            VideoRoom::VideoHosts.video_source?(remainder)
          end

        next unless pure_source

        paragraph["class"] = [paragraph["class"], "kpv-source-line"].compact.join(" ")
      end
  end
end
