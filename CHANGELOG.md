# Changelog

## 1.0.4 — 2026-12-27

修复浅色主题下视频房间右侧列表文字不可读（白底白字）：

- `.vrp__item` 文字颜色改用主题令牌 `var(--primary)`（原来用的是深色舞台的白色墨水 `--vrp-ink`，
  浅色主题下右侧白底看不见）；评论区加载提示同步改用 `var(--primary-medium)`。
- 修正无效的 `rgb(var(--primary-rgb) / NN%)`、`rgb(var(--always-black-rgb) / NN%)` 写法
  （这两个变量是逗号分隔的，旧写法会被浏览器丢弃，导致浅色主题下副行、tab、封面占位底色、
  时长角标背景与各处阴影/渐变失效），统一改为合法的 `rgb(var(...), NN%)`。

## 1.0.3 — 2026-12-27

修复 B 站视频在视频页重复显示 / 后台加载：

- 服务端 `video_room_body` 序列化时剥掉视频页重复的媒体节点（iframe、video、onebox 卡片、
  `bilibili-onebox-placeholder` 占位卡、只有一条视频地址的段落）：房间描述与手机详情不再
  生成隐藏的 B 站 iframe（正式站 30 集帖子从 30 个隐藏 iframe / 217 个 B 站请求降到只剩主播放器）。
- 视频内页、手机详情正文、房间描述的隐藏名单补上 `.bilibili-onebox-placeholder`：正式站装了
  `discourse-bilibili-onebox` 时它会把 iframe 换成占位卡（封面 + 播放键），之前漏了这条规则，
  导致 B 站合集帖的占位卡全部直接显示。

## 1.0.2 — 2026-12-26

CI 与发布工程修复（功能与 1.0.1 相同）：

- 升级前端 lint 依赖到 `@discourse/lint-configs ^3.9.1` 并重建 `pnpm-lock.yaml`，修复 CI
  `pnpm install --frozen-lockfile` 报 lockfile 过期（`ERR_PNPM_FROZEN_LOCKFILE_WITH_OUTDATED_LOCKFILE`）。
- 按 Ember 7 内置模板关键字迁移：移除 `fn` / `on` 的显式导入，修复新版 ESLint
  `discourse/ember-keywords` 与 `no-undef` 报错。
- 给 6 个插件模型补全 `annotaterb` schema 注释，修复 CI `Check Annotations`。
- 用 `stree` 统一插件 Ruby 代码格式，`bundle exec stree check` 0 警告。

## 1.0.1 — 2026-12-26

PC 房间页（`/video-room`）交互修复：

- 匿名打开 `/video-room` 不再落到「About the category」分类说明帖：推荐列表与默认话题只保留真正有视频
  （`video_room_meta.kind` 或分集）的话题；分类说明帖与无视频旧帖不再出现。
- 修复 YouTube / B 站视频在 PC 房间页完全不出弹幕：iframe 分支补上播放器注册（YouTube 走官方 IFrame API
  挂载点、B 站走 iframe 注册），`startTicking` 现在会启动；B 站无法读播放进度，按与内页/沉浸式一致的
  规则隐藏弹幕入口。
- 修复切推荐话题后弹幕不重载、视频集数残留导致播放器空白：话题变化时重置 `videoIndex`、弹幕 session、
  点赞/收藏/关注/展开/当前 tab/作者作品/封面失效状态并重新加载。
- 修复喜欢自己的帖子弹 403 错误框：自己的帖子不再渲染可点「喜欢」（有赞时只显示数字），沉浸式互动栏同步禁用。
- 修复 PC「收藏」第二次点取消不掉：保存服务端返回的 `bookmark_id`，取消时真正发 DELETE；点赞计数同步服务端返回值。
- 修复「TA的作品」永远为空：`/topics/created-by` 接口改传核心支持的 `category` 参数并过滤非视频话题。
- 「展开」按钮只在正文确实溢出时显示；正文不存在时不显示。
- 纯文本视频地址（`.kpv-source-line`）现在能被首楼解析为视频；底栏说明里不再露出源地址。
- 推荐列表封面缺失/404 时显示占位图标，不再留空白方块。
- PC 弹幕列表改用与视频内页/沉浸式相同的 `VideoRoomDanmakuList` 组件（虚拟滚动、时间格式化、点击定位、
  举报/删除/屏蔽菜单、跟随新弹幕），删除旧的 `.vrp__list-panel` 简易表格。
- 新增 QUnit 覆盖：话题列表过滤（`isVideoTopic` / `mapTopics`）。

## 1.0.0 — 2026-12-26

首个正式版。相对 0.4.0 的主要变化：

### 后台可配置的弹幕上限

- 新增 `video_room_danmaku_max_per_video`（默认 50000，0 = 不限）：单集弹幕总上限，
  用户发送与 B 站导入都会检查；到顶后拒绝新弹幕、导入自动截断。
- 新增 `video_room_danmaku_daily_limit`（默认 500，0 = 不限）：同一用户 24 小时内
  在同一集的手动发送上限；B 站导入的行不计入。
- 新增 `video_room_danmaku_max_onscreen`（默认 200，0 = 不限）：同屏最多显示的弹幕数，
  只影响显示不删弹幕；手机窄屏（< 480px）自动折半。
- 补齐 `video_room_danmaku_import_rate_limit`、`video_room_post_expand_lines` 的中英文设置说明。

### 弹幕展示

- 滚动弹幕超过同屏上限时不再叠字；顶部 / 底部固定弹幕最多各 3 行。
- 桌面双栏、视频内页、手机沉浸式三处都支持：不透明度、速度、显示区域、字号（小 / 中 / 大），
  并记住在每个观众自己的浏览器里。
- 观众端屏蔽：按类型（滚动 / 顶部 / 底部 / 彩色）、关键词、发送者；弹幕菜单里可一键屏蔽发送者。
- 弹幕文本始终按纯文本渲染，颜色只接受 `#rrggbb`。

### 安全与健壮性

- 新增 `VideoRoom::SafeHttp`：对外下载统一做协议 / 主机白名单校验、DNS 解析后拦截内网与
  元数据地址（127/8、10/8、172.16/12、192.168/16、169.254/16、100.64/10、IPv6 回环等）、
  禁止重定向、流式大小上限、图片魔数校验。封面抓取与 B 站弹幕请求全部改走它。
- 服务端解析分集与封面时强制执行 `video_room_allowed_video_hosts` 白名单；前端消费服务端分集时
  走同一份白名单，内网 / 未授权外链不会被渲染成 `<video>` 或 `<img>`。
- 发送弹幕校验 `video_index` 存在、`at_ms` 不超过视频长度；弹幕与审核项在同一事务里创建。
- 举报原因只接受预设值；审核项 `type_source` 固定为插件名，修复 /review 偶发 translation missing。
- 同步任务与调度器遵守插件总开关；B 站连续失败熔断 10 分钟；分段请求数量与单次总时长封顶；
  同步记录 30 天自动清理；删帖时正确清理订阅对应的同步记录；迁移补全可重入守卫。
- 注册 `frame_src` / `media_src` 的 CSP 扩展（当前核心忽略，为未来版本准备）；三处播放器 iframe
  统一 `sandbox` 并去掉多余的 `allowfullscreen`。
- iOS Safari 自动播放被拒时不再静默：沉浸式显示「点击播放」。

### 本地化与界面

- 补齐审核队列缺失的 `review_label` / `review_topic` / `review_author` 与 zh_CN 的 `import.bad_bv`、
  `new_danmaku.one`；清除 `B站`、`视频` 等硬编码。
- 深色模式：桌面右栏 / 弹幕面板 / 卡片改用 Discourse 主题变量；视频舞台黑色统一为
  `rgb(var(--always-black-rgb))`，不再散落写死 `#fff` / `#000`。
- 右侧互动栏 / 顶栏补齐安全区适配。

### 修复

- 修复 B 站弹幕重导时「更新也被算成新增」导致同步空跑计数不涨、自动停止失效的问题；
  重导保留本地的 `created_at` 与 `user_id`。
- 修复 0.4.0 遗留的 `topic-player.gjs` 整文件 CRLF 与 ESLint / Stylelint / Prettier 问题。
- 修复已过时的 `danmaku-data` 重试用例与无法运行的沉浸式 acceptance 用例。

### 开发与发版

- CI 复用的 `discourse/.github` 工作流固定到 commit SHA。
- RSpec、QUnit、RuboCop、ESLint、Stylelint、Prettier 全部归零。
