# frozen_string_literal: true

# name: discourse-video-room
# about: 视频房间：整屏播放页（桌面双栏 / 手机竖滑）与弹幕
# version: 1.0.2
# authors: kpann
# required_version: 2026.11.0-latest
# 写 2026.11.0-latest 而不是 2026.11.0：核心发布的版本串是 2026.11.0-latest.1，
# 按 Gem::Version 它小于 2026.11.0（预发布 < 正式版），写成 2026.11.0 会让这条线上的站
# 直接激活不了插件。更老的版本没有验证过，装之前请先在目标站上跑一遍 spec。

enabled_site_setting :video_room_enabled

register_asset "stylesheets/common/video-room.scss"
register_asset "stylesheets/common/video-room-immersive.scss"
register_asset "stylesheets/common/video-room-list-card.scss"

# 核心当前版本对 frame_src/media_src 还没有开放扩展（会被忽略），先登记好：
# 以后核心收紧/开放默认 CSP 时，外链播放器与 hls.js 的 blob: 不会被误拦。
extend_content_security_policy(
  frame_src: %w[
    https://www.youtube.com
    https://www.youtube-nocookie.com
    https://player.bilibili.com
  ],
  media_src: %w[blob:],
)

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
  require_relative "app/controllers/video_room/topic_meta_controller"
  require_relative "lib/video_room/permissions"
  require_relative "app/models/video_room/topic_meta"
  require_relative "lib/video_room/topic_meta_parser"
  require_relative "lib/video_room/topic_extension"
  require_relative "app/models/video_room/episode"
  require_relative "app/models/video_room/danmaku_sync_subscription"
  require_relative "app/models/video_room/danmaku_sync_run"
  require_relative "lib/video_room/video_bounds"
  require_relative "lib/video_room/danmaku_import_status"
  require_relative "lib/video_room/danmaku_importer"
  require_relative "lib/video_room/episode_sync"
  require_relative "lib/video_room/source_line"
  require_relative "lib/video_room/safe_http"
  require_relative "lib/video_room/bilibili_danmaku"
  require_relative "lib/video_room/cover_fetcher"
  require_relative "app/jobs/regular/video_room_fetch_cover"
  require_relative "app/jobs/regular/video_room_import_danmaku"
  require_relative "app/jobs/regular/video_room_sync_danmaku"
  require_relative "app/jobs/scheduled/video_room_danmaku_sync_scheduler"
  require_relative "app/controllers/video_room/danmaku_sync_controller"

  # 举报进官方审核队列，员工在 /review 里用熟悉的那套界面处理。
  register_reviewable_type ReviewableVideoRoomDanmaku

  # 视频卡片要的封面与时长，读自己的表（app/models/video_room/topic_meta.rb）。
  # 不再读 kpann-video-page 留下的 topic_custom_fields：
  # 那份数据跟着别人的插件生命周期走，那个插件一关就没人写也没人序列化。
  #
  # 预加载：一页 30 条帖子逐条查就是 30 次 SQL。
  # 用官方的 register_topic_preloader_associations 挂 has_one 关联，
  # 核心在 TopicList 里一次 preload 完，序列化时只读内存。
  add_to_serializer(:topic_list_item, :video_room_meta) do
    meta = object.video_room_topic_meta
    meta&.payload
  end

  add_to_serializer(:topic_view, :video_room_meta) { object.topic.video_room_topic_meta&.payload }

  # 「更多视频」与详情面板的正文。
  #
  # 不用核心的 topic.excerpt（它把换行压成空格、并且截到 255 字），
  # 也不再用自己截到 600 字的纯文本：这里直接给首楼 **完整的 cooked**，
  # 前一秒说明「与视频内页主帖完全一致」，后一秒又截一刀就对不上了。
  # cooked 是核心已经烘焙好的 HTML（含净化），前端按 HTML 渲染。
  add_to_serializer(:topic_list_item, :video_room_body) do
    ::VideoRoom::TopicMeta.body_for(object.first_post)
  end

  add_to_serializer(:topic_view, :video_room_body) do
    # topic_view 的 object 是 TopicView，没有 first_post；首楼在它的 topic 上。
    ::VideoRoom::TopicMeta.body_for(object.topic.first_post)
  end

  # 每一集的标题与封面（B 站 iframe 自己不带这两样，只能服务端补）。
  add_to_serializer(:topic_view, :video_room_episodes) do
    ::VideoRoom::Episode.payloads_for(object.topic)
  end

  # 列表里也要能一次拿到分集：沉浸式切屏时合集入口要立刻能显示「1/4」，
  # 不必先等 /t/<id>.json。只在视频分类下发，别的分类不增加响应体积。
  add_to_serializer(
    :topic_list_item,
    :video_room_episodes,
    include_condition: -> { ::VideoRoom::TopicMeta.video_category?(object.category_id) },
  ) { ::VideoRoom::Episode.payloads_for(object) }

  # 预加载：列表一页 30 条，逐条查 TopicMeta 就是 30 次 SQL。
  # 官方口子是 register_topic_preloader_associations（discourse-solved 也是这么挂的）。
  # 必须先给 Topic 挂上关联，再登记 preloader；反过来会在列表序列化前
  # 出现 AssociationNotFoundError（PC /video-room 的分类列表就因此 500）。
  ::Topic.prepend(::VideoRoom::TopicExtension)
  register_topic_preloader_associations(:video_room_topic_meta)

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
    subscription_ids = VideoRoom::DanmakuSyncSubscription.where(topic_id: topic.id).pluck(:id)
    if subscription_ids.present?
      VideoRoom::DanmakuSyncRun.where(subscription_id: subscription_ids).delete_all
    end
    VideoRoom::Danmaku.where(topic_id: topic.id).delete_all
    VideoRoom::DanmakuSyncSubscription.where(topic_id: topic.id).delete_all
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

    # 视频帖的首楼烘焙完成时，顺手把封面与平台算出来落库。
    # 放在这里而不是每次请求现算：一页 30 条帖子现算就是 30 次 HTML 解析。
    next if post.post_number != 1

    # 先打标记，再解析：sync! 只读不改 doc，顺序上先标记能让落库的 HTML 与正文一致
    ::VideoRoom::SourceLine.mark!(doc)

    ::VideoRoom::TopicMetaParser.sync!(topic, doc.to_html)
    ::VideoRoom::EpisodeSync.sync!(topic, doc.to_html)
    ::VideoRoom::DanmakuSyncSubscription.reconcile_topic!(topic)
  end
end
