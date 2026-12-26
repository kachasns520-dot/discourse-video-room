# discourse-video-room

Discourse 的视频房间插件：整屏播放页（桌面双栏 / 手机竖滑）、弹幕、合集。

## 功能

- 视频分类的话题列表卡片与整屏播放页
- 手机竖滑切换视频，桌面左右两栏
- 弹幕：输入、列表、点赞、举报（走官方 /review）、本人 5 分钟内可撤销
- 支持站内 mp4、m3u8（hls.js）、YouTube、B 站外链

## 依赖

- Discourse `2026.11.0-latest` 或更新（版本串要带 `-latest`：核心实际发布的是 `2026.11.0-latest.1`，
  按 Gem::Version 它小于 `2026.11.0`，`plugin.rb` 里写 `2026.11.0` 会让这条线的站直接加载不了插件）
- Rails 8.0 或更新（迁移文件用 `ActiveRecord::Migration[8.0]`）
- 无额外 gem
- 随包携带 hls.js 1.7.4（Apache-2.0），许可证见 `THIRD_PARTY_NOTICES.md`

## 设置

- `video_room_enabled` 总开关
- `video_room_category` 视频房间读取的分类
- `video_room_danmaku_*` 弹幕相关（开关、分类、长度、信任等级、彩色群组、限流）
  - 发送限流 `video_room_danmaku_rate_limit`（默认 10 条/分钟/人）
  - 单集总上限 `video_room_danmaku_max_per_video`（默认 50000，0 = 不限；用户发送与 B 站导入都算）
  - 单用户每日上限 `video_room_danmaku_daily_limit`（默认 500，0 = 不限；只算手动发送）
  - 同屏显示上限 `video_room_danmaku_max_onscreen`（默认 200，0 = 不限；手机窄屏自动折半，只影响显示）
  - 管理员导入限流 `video_room_danmaku_import_rate_limit`（默认 5 次/分钟）
- `video_room_allowed_video_hosts` 外站视频文件白名单（服务端解析与前端渲染都会执行）
- `video_room_post_expand_lines` 视频帖首楼正文默认折叠行数

## 弹幕显示

- 滚动弹幕占满轨道时不再叠在一起；顶部 / 底部固定弹幕最多各 3 行；同屏超出上限的弹幕先不上屏，仍在弹幕列表里。
- 观众偏好存在浏览器本地（`video-room:danmaku-prefs`）：不透明度、速度、显示区域、字号（小 / 中 / 大）。
- 观众端屏蔽：按类型（滚动 / 顶部 / 底部 / 彩色）、关键词、发送者；点弹幕的菜单里可直接屏蔽发送者。
- iOS Safari 自动播放被拒时会显示「点击播放」，不会静默黑屏。

## 安全

- 所有对外下载（B 站封面 / 接口 / 弹幕）统一走 `VideoRoom::SafeHttp`：只允许白名单域名，
  解析后拦截内网与云元数据地址（127/8、10/8、172.16/12、192.168/16、169.254/16、100.64/10、
  IPv6 回环等），禁止重定向，流式大小上限，图片校验魔数。
- 服务端解析分集与封面时强制执行 `video_room_allowed_video_hosts`；外站 poster / 未授权 file 地址不入库。
- 弹幕正文只按纯文本渲染（canvas / Glimmer 文本插值），颜色只接受 `#rrggbb`。
- 插件在 `plugin.rb` 里登记了 `frame_src` / `media_src` 的 CSP 扩展（当前核心版本会忽略，为后续收紧准备）。

## 升级与回滚

- 从 0.4.0 升级：启用插件后会跑 7 个已有迁移（均已带可重入守卫），无需手工操作。
- 回滚：发布前快照见测试站 `/root/plugin-backups/discourse-video-room-pre-1.0.0-20261226/`，
  内含 git bundle、工作树 tar、插件表 SQL 与 `RESTORE.md`。

## 内容审核

弹幕走核心的 WordWatcher，和帖子回复同一套规则：命中屏蔽词直接拒绝，命中需审核词存为待审不进公开列表，命中替换词落库前替换。

## 隐私与用户生命周期

- 匿名化：交给核心。`UserAnonymizer` 会把用户名换成 `anonXXXX`、内容保留（与帖子、chat 消息一致），
  插件不接管 `:user_anonymized`（它的事务里写不了 `user_id` 非空的表，历史上这么写会整笔回滚）。
- 彻底删除：监听 `:user_destroyed`，把那个人的弹幕软删（`deleted_at`）。
- 实时广播：范围跟着话题的可见性走（`Topic#secure_audience_publish_messages`）。
  公开话题不限；读受限分类只推给那几条 group_id；读受限但名单为空时干脆不推。

## 开发

    bin/rails plugin:spec[discourse-video-room]

## 许可

MIT

## 外站文件视频白名单

`video_room_allowed_video_hosts`（host_list）只填域名，不填协议、端口、路径。
精确匹配、忽略大小写和末尾的点；子域名必须单独列出。默认留空禁止外站 file 类播放，本站文件与 YouTube/B站 embed 不受影响。

允许域名上的 m3u8 地址单独成行会使用插件 Onebox 转成 `<video><source>`。
mp4/webm/mov/ogv 继续使用核心 VideoOnebox，视频房间前端仍检查同一白名单。
已有帖子的旧 Onebox 缓存不会因修改设置立即更新，需要管理员对相关帖子重新烘焙。
白名单只校验媒体入口 URL，不限制 CDN 重定向、HLS 清单内部分片、密钥或原生 Safari 的子请求；不应把它当成浏览器网络防火墙。

## 弹幕列表与 API

列表每行固定 40px，只挂载可见区和 overscan。打开时按当前播放进度定位一次，之后不跟随播放滚动，也不暂停视频。
实时消息继续进入播放层，列表维持打开时的水位快照；顶部的新弹幕按钮显式刷新，刷新时保留首个可见行及行内偏移。

`GET /video-room/danmaku/:topic_id/:video_index.json` 新增：

- `buckets: [{minute, count}]`：当前话题/视频的公开弹幕分钟计数，省略零条分钟。
- `snapshot_id`：后续范围查询带回该水位，排除后来创建的弹幕。
- `metadata_only=true`：只取计数与权限，不取行。
- `from_ms` / `to_ms`：左闭右开区间 `[from_ms, to_ms)`。
- `include_buckets=false`：范围取数时省略计数查询。
- `limit`：1–2000；超出一页时返回 `next_cursor: {at_ms, id}`，下页传 `after_ms` / `after_id` 与同一个 snapshot_id。

列表数据按需取分钟；同一分钟很密集时继续按游标取完，不会被 2000 条截断。快照固定新增水位，不是数据库 MVCC 快照；打开期间被删除/隐藏的条目在刷新或重新打开后重新计算。

前端测试：访问开发站 `/tests?target=discourse-video-room`（需要构建 test assets）。

## 画面比例与弹幕层

弹幕层、全屏命中区按视频的**真实画面比例**铺，不再固定 16:9：

- 站内 `<video>`：读 `videoWidth / videoHeight`。
- YouTube：跨域 iframe 读不到尺寸。用原始比例缩略图
  `https://i.ytimg.com/vi/<id>/oar2.jpg` 的 `naturalWidth / naturalHeight` 反推，
  结果按 videoId 缓存在 `localStorage`，取不到时回落 16:9，不影响播放。
  `maxresdefault` / `hqdefault` 永远是 16:9 / 4:3（竖屏补黑边），**不能**用来判方向。
- 页面把 `--vr-aspect`（如 `1080 / 1440`）和 `--vr-ratio`（如 `0.75`）写在舞台上，
  弹幕层用容器查询单位算出与画面等大的居中盒子。

## 测试

    # 后端
    RAILS_ENV=test LOAD_PLUGINS=1 bin/rspec plugins/discourse-video-room/spec
    # 后端风格
    bin/rubocop plugins/discourse-video-room
    # 前端 lint（在插件目录里，使用 /src/node_modules/.bin）
    eslint assets/javascripts test/javascripts
    stylelint 'assets/stylesheets/**/*.scss' --allow-empty-input
    prettier 'assets/stylesheets/**/*.scss' '{assets,test}/javascripts/**/*.{js,gjs}' --check
    # 前端测试：先停 watcher，构建 test assets，再跑 QUnit
    RAILS_ENV=test LOAD_PLUGINS=1 script/assemble_ember_build.rb
    RAILS_ENV=test LOAD_PLUGINS=1 QUNIT_REUSE_BUILD=1 bin/qunit --standalone --target discourse-video-room
    # 或打开 /tests?target=discourse-video-room
