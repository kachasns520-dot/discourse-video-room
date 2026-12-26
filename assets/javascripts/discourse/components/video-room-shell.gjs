import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { concat, fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import didUpdate from "@ember/render-modifiers/modifiers/did-update";
import willDestroy from "@ember/render-modifiers/modifiers/will-destroy";
import { service } from "@ember/service";
import { trustHTML } from "@ember/template";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { nativeShare } from "discourse/lib/pwa-utils";
import { clipboardCopy } from "discourse/lib/utilities";
import dAvatar from "discourse/ui-kit/helpers/d-avatar";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import DanmakuLayer from "../lib/danmaku-layer.js";
import {
  fontScaleOf,
  loadDanmakuPrefs,
  saveDanmakuPrefs,
} from "../lib/danmaku-prefs.js";
import DanmakuSession from "../lib/danmaku-session.js";
import {
  toggleBookmark,
  toggleFollow,
  toggleLike,
} from "../lib/post-actions.js";
import mapTopics, { isVideoTopic } from "../lib/topic-list.js";
import { createPlayer } from "../lib/video-player.js";
import VideoRoomComments from "./video-room-comments.gjs";
import VideoRoomDanmakuList from "./video-room-danmaku-list.gjs";

const LIKE_ACTION = 2;
const TICK_MS = 100;

/**
 * 视频房间（桌面）：版式照 LightSNS 的视频详情页。
 *
 * 左边整块画面，画面里叠弹幕层、右侧竖排互动栏、底部信息块、自绘控制条与弹幕条；
 * 右边 420 固定栏放四个 tab。数据全部由路由的 model() 带进来，
 * 这里的动作一律走 Discourse 自己的接口。
 */
export default class VideoRoomShell extends Component {
  @service siteSettings;
  @service currentUser;
  @service router;
  @service capabilities;
  @service messageBus;
  @service dialog;

  @tracked videoIndex;
  @tracked danmakuRows = [];
  @tracked draft = "";
  @tracked sending = false;
  @tracked canSend = false;
  @tracked canColor = false;
  @tracked style = "scroll";
  @tracked color = "#ffffff";
  @tracked palette = ["#ffffff"];
  @tracked tab = "recommend";
  @tracked moreUrl = null;
  @tracked loadingMore = false;
  @tracked extraTopics = [];
  @tracked expanded = false;
  @tracked canExpand = false;
  @tracked showPalette = false;
  @tracked showSettings = false;
  @tracked showList = false;
  @tracked danmakuOn = true;
  @tracked area = 1;
  @tracked opacity = 100;
  @tracked speed = 100;
  @tracked font = "medium";
  @tracked showScroll = true;
  @tracked showTop = true;
  @tracked showBottom = true;
  @tracked showColor = true;
  @tracked keyword = "";
  @tracked blockedUsers = [];
  @tracked liked = false;
  @tracked likeCount = 0;
  @tracked bookmarked = false;
  @tracked following = false;
  @tracked authorTopics = [];
  @tracked paused = true;
  @tracked muted = false;
  @tracked currentMs = 0;
  @tracked durationMs = 0;
  @tracked aspect = "16 / 9";
  @tracked selectedDanmaku = null;
  @tracked danmakuMenuAt = { left: 0, top: 0 };
  @tracked danmakuSubmenu = null;

  // 必须 @tracked：弹幕列表用 @session 监听它，换集时 #ensureSession 会换新实例。
  @tracked session = null;
  video = null;
  player = null;
  backdrop = null;
  layer = null;
  layerElement = null;
  intervalId = null;
  currentTopicId = null;
  lastMs = -1;
  listeners = [];

  constructor(owner, args) {
    super(owner, args);
    this.videoIndex = args.model?.initialVideo || 0;
    this.currentTopicId = args.model?.topicId || null;
    const prefs = loadDanmakuPrefs();
    this.opacity = prefs.opacity;
    this.speed = prefs.speed;
    this.area = prefs.area;
    this.font = prefs.font;
    this.showScroll = prefs.showScroll;
    this.showTop = prefs.showTop;
    this.showBottom = prefs.showBottom;
    this.showColor = prefs.showColor;
    this.keyword = prefs.keyword;
    this.blockedUsers = prefs.blockedUsers;
    this.readPostState();
  }

  get maxOnscreen() {
    return Number(this.siteSettings.video_room_danmaku_max_onscreen) || 0;
  }

  get filterPrefs() {
    return {
      showScroll: this.showScroll,
      showTop: this.showTop,
      showBottom: this.showBottom,
      showColor: this.showColor,
      keyword: this.keyword,
      blockedUsers: this.blockedUsers,
    };
  }

  get danmakuAvailable() {
    return this.currentVideo?.kind !== "bilibili";
  }

  get canLike() {
    const post = this.firstPost;
    if (!this.currentUser || !post || !post.user_id) {
      return true;
    }
    return post.user_id !== this.currentUser.id;
  }

  get listBaseUrl() {
    return "/video-room/danmaku/" + this.topicId + "/" + (this.videoIndex || 0);
  }

  get topics() {
    return [...(this.args.model?.topics || []), ...this.extraTopics];
  }

  get videos() {
    return this.args.model?.videos || [];
  }

  get topicId() {
    return this.args.model?.topicId || null;
  }

  get detail() {
    return this.args.model?.detail || null;
  }

  // 底部说明：首楼完整的 cooked（与视频内页主帖一致）。
  //
  // 以前这里显示的是 this.detail.title（帖子标题），既不是正文也不是说明，
  // 而「更多视频」那一栏读的是被截断的摘要 —— 两处都不是内页内容。
  // 现在统一走服务端给的 video_room_body，渲染时按 HTML 处理。
  get body() {
    const raw =
      this.args.model?.detail?.video_room_body || this.args.model?.body || null;
    return raw ? trustHTML(raw) : null;
  }

  // 正文里有没有真内容：只有视频链接的帖子显示一行空白说明很怪，干脆不显示。
  get hasBody() {
    return !!this.body;
  }

  get firstPost() {
    return this.args.model?.firstPost || null;
  }

  get author() {
    return this.detail?.details?.created_by?.username || null;
  }

  get creator() {
    return this.detail?.details?.created_by || null;
  }

  get maxLength() {
    return this.siteSettings.video_room_danmaku_max_length;
  }

  get hasMoreTopics() {
    return !!this.nextTopicsUrl;
  }

  get nextTopicsUrl() {
    return this.moreUrl || this.args.model?.moreUrl || null;
  }

  get currentVideo() {
    return this.videos[this.videoIndex] || null;
  }

  get playerSlots() {
    const video = this.currentVideo;
    return [
      {
        key: `${this.topicId}:${this.videoIndex}:${video?.kind || ""}:${video?.videoId || video?.src || video?.embed || ""}`,
      },
    ];
  }

  get danmakuCount() {
    // 先读 tracked 的 danmakuRows，保证 session 加载出新行时模板会重算。
    const loaded = this.danmakuRows.length;
    return this.session?.totalCount ?? loaded;
  }

  get hasCollection() {
    return this.videos.length > 1;
  }

  get episodeLabels() {
    return this.videos.map((video, index) => {
      const base = i18n("video_room.episode") + " " + (index + 1);
      return video.title ? base + " · " + video.title : base;
    });
  }

  get collectionMeta() {
    return (
      i18n("video_room.episode") +
      " " +
      (this.videoIndex + 1) +
      " / " +
      this.videos.length
    );
  }

  get activeTopicId() {
    return this.topicId;
  }

  get commentCount() {
    return Math.max(0, (this.detail?.posts_count || 1) - 1);
  }

  get metaLine() {
    const created = this.detail?.created_at;
    if (!created) {
      return "";
    }
    const date = new Date(created);
    const pad = (n) => String(n).padStart(2, "0");
    const stamp =
      date.getFullYear() +
      "-" +
      pad(date.getMonth() + 1) +
      "-" +
      pad(date.getDate()) +
      " " +
      pad(date.getHours()) +
      ":" +
      pad(date.getMinutes());
    return (
      stamp + " · " + (this.detail?.views || 0) + " " + i18n("video_room.views")
    );
  }

  get canSubmit() {
    return this.canSend && !this.sending && this.draft.trim().length > 0;
  }

  get areaOptions() {
    return [
      { value: 0.25, label: i18n("video_room.area_quarter") },
      { value: 0.5, label: i18n("video_room.area_half") },
      { value: 0.75, label: i18n("video_room.area_three") },
      { value: 1, label: i18n("video_room.area_full") },
    ];
  }

  get styleOptions() {
    return [
      { value: "scroll", label: i18n("video_room.style_scroll") },
      { value: "top", label: i18n("video_room.style_top") },
      { value: "bottom", label: i18n("video_room.style_bottom") },
    ];
  }

  get fontOptions() {
    return [
      { value: "small", label: i18n("video_room.font_small") },
      { value: "medium", label: i18n("video_room.font_medium") },
      { value: "large", label: i18n("video_room.font_large") },
    ];
  }

  // 只有站内视频（有 src）才由我们负责播放键；iframe 交给平台自己。
  get showCenterPlay() {
    return !!this.currentVideo?.src && this.paused;
  }

  get progressPercent() {
    if (!this.durationMs) {
      return 0;
    }
    return Math.min(100, (this.currentMs / this.durationMs) * 100);
  }

  get selectedDanmakuAt() {
    if (!this.selectedDanmaku) {
      return "";
    }
    return this.timeText(this.selectedDanmaku.at_ms || 0);
  }

  get flagReasons() {
    return [
      { value: "off_topic", label: i18n("video_room.flag_off_topic") },
      { value: "inappropriate", label: i18n("video_room.flag_inappropriate") },
      { value: "spam", label: i18n("video_room.flag_spam") },
    ];
  }

  get danmakuMenuStyle() {
    return trustHTML(
      "left:" +
        this.danmakuMenuAt.left +
        "px;top:" +
        this.danmakuMenuAt.top +
        "px"
    );
  }

  get screenStyle() {
    return trustHTML(`--vrp-aspect: ${this.aspect};`);
  }

  get dotStyle() {
    return trustHTML(`background-color: ${this.color};`);
  }

  // 分类不止一页：按 more_topics_url 接着取，拼到列表后面。
  @action
  async loadMoreTopics() {
    const url = this.nextTopicsUrl;
    if (!url || this.loadingMore) {
      return;
    }
    this.loadingMore = true;
    try {
      const payload = await ajax(url);
      const fresh = mapTopics(payload);
      const known = new Set(this.topics.map((topic) => topic.id));
      this.extraTopics = [
        ...this.extraTopics,
        ...fresh.filter((topic) => !known.has(topic.id)),
      ];
      this.moreUrl = payload.topic_list?.more_topics_url || null;
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.loadingMore = false;
    }
  }

  timeText(ms) {
    const total = Math.max(0, Math.round(ms / 1000));
    const m = Math.floor(total / 60);
    const s = String(total % 60).padStart(2, "0");
    return m + ":" + s;
  }

  readPostState() {
    const summary = (this.firstPost?.actions_summary || []).find(
      (row) => row.id === LIKE_ACTION
    );
    this.liked = !!summary?.acted;
    this.likeCount = summary?.count ?? this.detail?.like_count ?? 0;
    // 只看首楼自己那一条：topic 级 bookmarked 会把任一回复的收藏也算进来。
    this.bookmarked = !!this.firstPost?.bookmarked;
    this.following = (this.detail?.notification_level || 1) >= 2;
  }

  @action
  mountStage() {
    // 手机不开这一页：手机上视频就是沉浸式那一套。
    if (!this.capabilities.viewport.sm) {
      this.router.replaceWith("video-room-immersive", {
        queryParams: { topic: this.topicId, v: this.videoIndex || 0 },
      });
      return;
    }

    this.loadDanmaku();
    this.loadAuthorTopics();
  }

  async loadAuthorTopics() {
    const username = this.author;
    if (!username) {
      return;
    }
    try {
      const category = this.siteSettings.video_room_category;
      const data = await ajax("/topics/created-by/" + username + ".json", {
        // 核心 created-by 接口的 TopicQuery 参数是 category（category_id 会被忽略）
        data: category ? { category } : {},
      });
      this.authorTopics = (data?.topic_list?.topics || []).filter(
        (topic) =>
          topic.id !== this.topicId &&
          (!category || Number(topic.category_id) === Number(category)) &&
          isVideoTopic(topic)
      );
    } catch {
      this.authorTopics = [];
    }
  }

  async loadDanmaku() {
    if (!this.topicId) {
      return;
    }
    this.#ensureSession();
    await this.session.load();
  }

  @action
  switchTopic(topicId) {
    if (!topicId || topicId === this.topicId) {
      return;
    }
    this.router.transitionTo("video-room", {
      queryParams: { topic: topicId, v: null },
    });
  }

  @action
  async switchVideo(index, event) {
    event?.stopPropagation?.();
    if (index === this.videoIndex || !this.videos[index] || index < 0) {
      return;
    }
    this.layer?.clear();
    this.lastMs = -1;
    this.currentMs = 0;
    this.durationMs = 0;
    this.selectedDanmaku = null;
    this.videoIndex = index;
    this.danmakuRows = [];
    this.#applyDanmakuPrefs();
    this.syncUrl();
    await this.loadDanmaku();
  }

  @action
  stepVideo(delta, event) {
    event?.stopPropagation();
    this.switchVideo(this.videoIndex + delta);
  }

  @action
  goBack(event) {
    event?.stopPropagation();
    this.router.transitionTo("discovery");
  }

  syncUrl() {
    if (!this.topicId || typeof window === "undefined") {
      return;
    }
    const params = new URLSearchParams();
    params.set("topic", String(this.topicId));
    if (this.videoIndex > 0) {
      params.set("v", String(this.videoIndex));
    }
    window.history.replaceState(null, "", "?" + params.toString());
  }

  @action
  registerVideo(element) {
    this.detachVideo();
    this.video = element;
    this.player = createPlayer(this.currentVideo, {
      videoElement: element,
      onPlayBlocked: () => {
        this.paused = true;
      },
    });

    const onPlay = () => {
      this.paused = false;
      this.backdrop?.play().catch(() => {});
    };
    const onPause = () => {
      this.paused = true;
      this.backdrop?.pause();
    };
    const onTime = () => this.syncClock();
    const onMeta = () => this.syncClock();

    element.addEventListener("play", onPlay);
    element.addEventListener("pause", onPause);
    element.addEventListener("timeupdate", onTime);
    element.addEventListener("loadedmetadata", onMeta);
    this.listeners = [
      [element, "play", onPlay],
      [element, "pause", onPause],
      [element, "timeupdate", onTime],
      [element, "loadedmetadata", onMeta],
    ];

    this.paused = element.paused;
    this.muted = element.muted;
    this.syncClock();
    this.startTicking();
  }

  syncClock() {
    if (!this.video) {
      return;
    }
    this.syncBackdrop(false);
    if (this.video.videoWidth && this.video.videoHeight) {
      this.aspect = this.video.videoWidth + " / " + this.video.videoHeight;
    }
    this.currentMs = Math.round((this.player?.currentTime || 0) * 1000);
    this.durationMs = Math.round((this.player?.duration || 0) * 1000);
  }

  detachVideo() {
    this.listeners.forEach(([element, name, handler]) =>
      element.removeEventListener(name, handler)
    );
    this.listeners = [];
    this.player?.destroy?.();
    this.player = null;
  }

  // 上下黑边用一版模糊的自己铺满（LightSNS 用封面，这里的帖子没有封面，直接拿自己的画面）
  @action
  registerBackdrop(element) {
    this.backdrop = element;
    this.syncBackdrop(true);
  }

  syncBackdrop(force) {
    if (!this.backdrop || !this.video) {
      return;
    }
    if (
      force ||
      Math.abs(this.backdrop.currentTime - this.video.currentTime) > 0.3
    ) {
      this.backdrop.currentTime = this.video.currentTime || 0;
    }
    this.backdrop.muted = true;
  }

  // 点一条弹幕：弹动作菜单（举报 / 删除）。位置夹在画面内，避免跑出边界。
  @action
  openDanmakuMenu(row, event) {
    const layer = this.layerElement;
    if (!layer || !row) {
      return;
    }
    // 菜单是 .vrp__left 里的绝对定位子元素，弹幕的 rect 是视口坐标，
    // 先减掉左侧画面区的原点，否则菜单会偏到画面外。
    const host = document.querySelector(".vrp .vrp__left") || layer;
    const hostRect = host.getBoundingClientRect();
    const rect = event?.currentTarget?.getBoundingClientRect?.();
    const width = 240;
    const height = 168;
    const centerX = rect
      ? rect.x - hostRect.x + rect.width / 2
      : hostRect.width / 2;
    const rawTop = rect ? rect.y - hostRect.y + rect.height + 8 : 8;
    const left = Math.min(
      Math.max(8, centerX - width / 2),
      Math.max(8, hostRect.width - width - 8)
    );
    const top = Math.min(
      Math.max(8, rawTop),
      Math.max(8, hostRect.height - height - 8)
    );
    this.danmakuMenuAt = { left, top };
    this.danmakuSubmenu = null;
    this.selectedDanmaku = row;
    if (this.player?.playing) {
      this.player.pause();
    }
  }

  @action
  closeDanmakuMenu() {
    this.selectedDanmaku = null;
    this.danmakuSubmenu = null;
  }

  @action
  backDanmakuMenu() {
    this.danmakuSubmenu = null;
  }

  @action
  showDanmakuReport() {
    this.danmakuSubmenu = "report";
  }

  @action
  showDanmakuDelete() {
    this.danmakuSubmenu = "delete";
  }

  @action
  async reportDanmaku(event) {
    const row = this.selectedDanmaku;
    if (!row) {
      return;
    }
    const ok = await this.session?.flag(
      row,
      event?.target?.dataset?.value || ""
    );
    if (ok) {
      this.closeDanmakuMenu();
    }
  }

  @action
  async deleteDanmaku() {
    const row = this.selectedDanmaku;
    if (!row) {
      return;
    }
    const ok = await this.session?.remove(row);
    if (ok) {
      this.closeDanmakuMenu();
    }
  }

  @action
  blockDanmakuUser(row) {
    const username = row?.username;
    if (!username) {
      return;
    }
    if (!this.blockedUsers.includes(username)) {
      this.blockedUsers = [...this.blockedUsers, username];
    }
    this.#applyDanmakuPrefs();
    this.#saveDanmakuPrefs();
    this.closeDanmakuMenu();
  }

  @action
  registerYoutubeHost(element) {
    this.detachVideo();
    this.player = createPlayer(this.currentVideo, {
      youtubeHost: element,
      onPlayBlocked: () => {
        this.paused = false;
      },
    });
    this.paused = false;
    this.muted = false;
    this.startTicking();
  }

  @action
  registerFrame(element) {
    this.detachVideo();
    this.player = createPlayer(this.currentVideo, { iframe: element });
    this.paused = false;
    this.startTicking();
  }

  @action
  handleTopicChange() {
    if (this.currentTopicId === this.topicId) {
      return;
    }
    this.currentTopicId = this.topicId;
    if (!this.topicId) {
      return;
    }
    this.resetTopicState();
    this.loadDanmaku();
    this.loadAuthorTopics();
    requestAnimationFrame(() => {
      const el = document.querySelector(".vrp__desc");
      if (el) {
        this.measureDesc(el);
      }
    });
  }

  resetTopicState() {
    this.session?.destroy();
    this.session = null;
    this.layer?.clear();
    this.videoIndex = this.args.model?.initialVideo || 0;
    this.danmakuRows = [];
    this.extraTopics = [];
    this.moreUrl = null;
    this.authorTopics = [];
    this.lastMs = -1;
    this.currentMs = 0;
    this.durationMs = 0;
    this.expanded = false;
    this.canExpand = false;
    this.selectedDanmaku = null;
    this.danmakuSubmenu = null;
    this.showList = false;
    this.showSettings = false;
    this.showPalette = false;
    this.tab = "recommend";
    this.paused = false;
    this.muted = false;
    this.canSend = false;
    this.readPostState();
    this.#applyDanmakuPrefs();
  }

  @action
  registerLayer(element) {
    this.layerElement = element;
    this.layer?.destroy();
    this.layer = new DanmakuLayer(element);
    this.layer.onItemClick = this.openDanmakuMenu;
    this.#applyDanmakuPrefs();
    this.layer.setQueue(this.danmakuRows);
  }

  @action
  togglePlay(event) {
    event?.stopPropagation();
    // iframe（B 站 / YouTube）的播放交给平台自己：这里只处理站内 <video>。
    if (!this.player) {
      return;
    }
    if (this.player.playing) {
      this.player.pause();
    } else {
      this.player.play();
    }
  }

  @action
  toggleMute(event) {
    event?.stopPropagation();
    if (!this.player) {
      return;
    }
    this.player.setMuted(!this.player.muted);
    this.muted = this.player.muted;
  }

  @action
  seek(event) {
    if (!this.video || !this.durationMs) {
      return;
    }
    const rect = event.currentTarget.getBoundingClientRect();
    const ratio = Math.min(
      1,
      Math.max(0, (event.clientX - rect.left) / rect.width)
    );
    this.player?.seek((ratio * this.durationMs) / 1000);
    this.currentMs = Math.round(ratio * this.durationMs);
  }

  @action
  /**
   * 组件销毁时的全部清理。
   *
   * 逐项对照「谁在什么地方挂过东西」：
   *   intervalId   弹幕 tick 的 setInterval
   *   session      MessageBus 订阅（DanmakuSession#destroy 里退订）
   *   layer        canvas + 画面上的鼠标监听 + rAF 循环
   *   listeners    video 元素上的 play / pause / timeupdate / loadedmetadata
   *   player       播放器对象（video / YouTube 那套）
   */
  teardown() {
    this.stopTicking();
    this.session?.destroy();
    this.session = null;
    this.detachVideo();
    this.layer?.destroy();
    this.layer = null;
    this.video = null;
    this.backdrop = null;
  }

  startTicking() {
    this.stopTicking();
    this.intervalId = window.setInterval(() => this.tick(), TICK_MS);
  }

  stopTicking() {
    if (this.intervalId) {
      window.clearInterval(this.intervalId);
      this.intervalId = null;
    }
  }

  tick() {
    const player = this.player;
    if (!this.layer || !player?.ready) {
      return;
    }
    const ms = Math.round(player.currentTime * 1000);
    this.session?.ensureRange(ms, ms + 60000).catch(() => {});
    this.currentMs = ms;
    if (ms === this.lastMs) {
      return;
    }
    this.lastMs = ms;
    this.layer.tick(ms);
  }

  // 五个动作：全部走 Discourse 自己的接口
  @action
  async toggleLike(event) {
    event?.stopPropagation();
    const postId = this.firstPost?.id;
    if (!postId) {
      return;
    }
    if (!this.currentUser) {
      return this.router.transitionTo("login");
    }

    const result = await toggleLike(this.firstPost, this.liked);
    if (result) {
      this.liked = result.liked;
      this.likeCount = result.count;
    }
  }

  @action
  async toggleBookmark(event) {
    event?.stopPropagation();
    const postId = this.firstPost?.id;
    if (!postId) {
      return;
    }
    if (!this.currentUser) {
      return this.router.transitionTo("login");
    }

    const result = await toggleBookmark(this.firstPost, this.bookmarked);
    if (result) {
      this.bookmarked = result.bookmarked;
    }
  }

  @action
  openTopicPage() {
    const slug = this.detail?.slug;
    this.router.transitionTo(
      slug ? "/t/" + slug + "/" + this.topicId : "/t/" + this.topicId
    );
  }

  @action
  openComments(event) {
    event?.stopPropagation();
    this.tab = "comments";
  }

  @action
  async toggleFollow(event) {
    event?.preventDefault();
    event?.stopPropagation();
    if (!this.currentUser) {
      return this.router.transitionTo("login");
    }

    const result = await toggleFollow({ id: this.topicId }, this.following);
    if (result) {
      this.following = result.following;
      if (this.detail) {
        this.detail.notification_level = result.following ? 2 : 1;
      }
    }
  }

  // 分享走 Discourse 原生那套：能调系统分享面板就用它，否则复制话题的 share 地址。
  @action
  async share(event) {
    event?.stopPropagation();
    const slug = this.detail?.slug;
    const url =
      window.location.origin +
      (slug ? "/t/" + slug + "/" + this.topicId : "/t/" + this.topicId);
    const title = this.detail?.title || document.title;

    try {
      await nativeShare(this.capabilities, { url, title });
      return;
    } catch {
      // 没有系统分享面板：退回复制链接
    }

    try {
      await clipboardCopy(url);
    } catch {
      this.dialog.alert({ message: url });
    }
  }

  @action
  toggleExpand(event) {
    event?.stopPropagation();
    this.expanded = !this.expanded;
  }

  @action
  measureDesc(element) {
    if (this.expanded) {
      return;
    }
    this.canExpand = element.scrollHeight > element.clientHeight + 2;
  }

  @action
  hideBrokenCover(event) {
    event.target?.classList?.add("is-broken");
  }

  @action
  listCurrentMs() {
    return Math.round(this.currentMs || 0);
  }

  @action
  seekTo(ms) {
    const seconds = Math.max(0, (Number(ms) || 0) / 1000);
    try {
      this.player?.seek(seconds);
      this.currentMs = Math.round(seconds * 1000);
      this.lastMs = -1;
    } catch {
      // 元数据还没到时赋值会抛，忽略
    }
  }

  @action
  setTab(name) {
    this.tab = name;
  }

  // 没登录就点输入框：直接去登录页
  @action
  requireLogin(event) {
    if (!this.currentUser) {
      event?.target?.blur?.();
      this.router.transitionTo("login");
      return false;
    }
    return true;
  }

  @action
  updateDraft(event) {
    this.draft = event.target.value;
  }

  @action
  togglePalette(event) {
    event?.stopPropagation();
    this.showPalette = !this.showPalette;
    this.showSettings = false;
    this.showList = false;
  }

  @action
  toggleSettings(event) {
    event?.stopPropagation();
    this.showSettings = !this.showSettings;
    this.showPalette = false;
    this.showList = false;
  }

  @action
  toggleList(event) {
    event?.stopPropagation();
    this.showList = !this.showList;
    this.showPalette = false;
    this.showSettings = false;
  }

  @action
  toggleDanmaku(event) {
    event?.stopPropagation();
    this.danmakuOn = !this.danmakuOn;
    this.#applyDanmakuPrefs();
  }

  swatchStyle(value) {
    return trustHTML(`background-color: ${value};`);
  }

  @action
  pickColor(value) {
    this.color = value;
    this.showPalette = false;
  }

  @action
  pickStyle(value) {
    this.style = value;
  }

  @action
  setOpacity(event) {
    this.opacity = Number(event.target.value);
    this.#applyDanmakuPrefs();
    this.#saveDanmakuPrefs();
  }

  @action
  setSpeed(event) {
    this.speed = Number(event.target.value);
    this.#applyDanmakuPrefs();
    this.#saveDanmakuPrefs();
  }

  @action
  setArea(value) {
    this.area = value;
    this.#applyDanmakuPrefs();
    this.#saveDanmakuPrefs();
  }

  @action
  setFont(value) {
    this.font = value;
    this.#applyDanmakuPrefs();
    this.#saveDanmakuPrefs();
  }

  @action
  toggleType(name) {
    if (!["showScroll", "showTop", "showBottom", "showColor"].includes(name)) {
      return;
    }
    this[name] = !this[name];
    this.#applyDanmakuPrefs();
    this.#saveDanmakuPrefs();
  }

  @action
  updateKeyword(event) {
    this.keyword = event.target.value;
    this.#applyDanmakuPrefs();
    this.#saveDanmakuPrefs();
  }

  @action
  async send(event) {
    event.preventDefault();
    event.stopPropagation();
    if (!this.canSubmit || !this.topicId) {
      return;
    }

    const body = this.draft.trim();
    const atMs = Math.round((this.player?.currentTime || 0) * 1000);
    const style = this.style;
    const color = this.color;

    this.sending = true;
    this.draft = "";

    try {
      await this.session?.send(
        { body, atMs, style, color },
        { layer: this.layer }
      );
    } finally {
      this.sending = false;
    }
  }

  #applyDanmakuPrefs() {
    this.layer?.setOptions({
      area: this.area,
      visible: this.danmakuOn && this.danmakuAvailable,
      opacity: this.opacity / 100,
      speed: this.speed / 100,
      fontScale: fontScaleOf(this.font),
      maxOnscreen: this.maxOnscreen,
      filter: this.filterPrefs,
    });
  }

  #saveDanmakuPrefs() {
    saveDanmakuPrefs({
      opacity: this.opacity,
      speed: this.speed,
      area: this.area,
      font: this.font,
      showScroll: this.showScroll,
      showTop: this.showTop,
      showBottom: this.showBottom,
      showColor: this.showColor,
      keyword: this.keyword,
      blockedUsers: [...this.blockedUsers],
    });
  }

  #ensureSession() {
    if (
      this.session?.topicId === this.topicId &&
      this.session?.videoIndex === this.videoIndex
    ) {
      return;
    }
    this.session?.destroy();
    this.session = new DanmakuSession({
      topicId: this.topicId,
      videoIndex: this.videoIndex || 0,
    });
    this.session.onChange = (rows) => {
      this.danmakuRows = rows;
      this.canSend = this.session.canSend;
      this.canColor = this.session.canColor;
      this.palette = this.session.palette;
      if (!this.palette.includes(this.color)) {
        this.color = "#ffffff";
      }
      this.layer?.setQueue(rows);
    };
    this.session.onAppend = (row) => this.layer?.shoot?.(row);
    this.session.subscribe(this.messageBus);
  }

  <template>
    <div
      class="vrp"
      {{didInsert this.mountStage}}
      {{didUpdate this.handleTopicChange this.topicId}}
      {{willDestroy this.teardown}}
    >
      <section class="vrp__left">
        <div class="vrp__stage">
          {{#if this.currentVideo.src}}
            <div aria-hidden="true" class="vrp__backdrop">
              <video
                class="vrp__backdrop-video"
                muted
                playsinline
                preload="metadata"
                src={{this.currentVideo.src}}
                {{didInsert this.registerBackdrop}}
              ></video>
            </div>
          {{/if}}

          <div class="vrp__screen" style={{this.screenStyle}}>
            {{#each this.playerSlots key="key"}}
              {{#if this.currentVideo}}
                {{#if this.currentVideo.src}}
                  {{! 站内视频用浏览器原生控制条（底部播放键、进度、音量、全屏都在），
                    所以不在画面上再挂一层点击：挂了两边都会切一次，等于点不动。 }}
                  <video
                    class="vrp__player"
                    controls
                    playsinline
                    preload="metadata"
                    src={{this.currentVideo.src}}
                    {{didInsert this.registerVideo}}
                  ></video>
                {{else if (eq this.currentVideo.kind "youtube")}}
                  {{! 官方 IFrame API 会把挂载点原地换成 iframe：整个槽位由 keyed each 管，
                      切话题 / 换集时整块销毁重建，旧的 iframe 才不会留在画面上。 }}
                  <div class="vrp__yt-wrap">
                    <div
                      class="vrp__frame vrp__frame--yt"
                      {{didInsert this.registerYoutubeHost}}
                    ></div>
                  </div>
                {{else}}
                  {{! sandbox 里不写 allow-top-navigation：B 站播放器的封面层会调 top 跳转，
                    授了它就会把整页带去 B 站。交叉源 + allow-same-origin 不会让它读到本站。 }}
                  <iframe
                    allow="autoplay; fullscreen *; picture-in-picture"
                    class="vrp__frame"
                    frameborder="0"
                    sandbox="allow-same-origin allow-scripts allow-forms allow-presentation"
                    src={{this.currentVideo.embed}}
                    title={{i18n "video_room.video_frame_title"}}
                    {{didInsert this.registerFrame}}
                  ></iframe>
                {{/if}}
              {{/if}}
            {{/each}}

            <div class="vrp__danmaku" {{didInsert this.registerLayer}}></div>

            <div class="vrp__actions">
              {{#if this.author}}
                <div class="vrp__action vrp__action--avatar">
                  <a class="vrp__avatar" href={{concat "/u/" this.author}}>
                    {{dAvatar this.creator imageSize="large"}}
                  </a>
                  <button
                    class="vrp__plus {{if this.following 'is-on'}}"
                    title={{i18n "video_room.follow"}}
                    type="button"
                    {{on "click" this.toggleFollow}}
                  >
                    {{dIcon (if this.following "check" "plus")}}
                  </button>
                </div>
              {{/if}}

              {{#if this.canLike}}
                <button
                  class="vrp__action {{if this.liked 'is-on'}}"
                  type="button"
                  {{on "click" this.toggleLike}}
                >
                  <span class="vrp__action-icon">{{dIcon "heart"}}</span>
                  <span class="vrp__action-num">{{if
                      this.likeCount
                      this.likeCount
                      (i18n "video_room.like")
                    }}</span>
                </button>
              {{else if this.likeCount}}
                <span class="vrp__action vrp__action--static">
                  <span class="vrp__action-icon">{{dIcon "heart"}}</span>
                  <span class="vrp__action-num">{{this.likeCount}}</span>
                </span>
              {{/if}}

              <button
                class="vrp__action"
                type="button"
                {{on "click" this.openComments}}
              >
                <span class="vrp__action-icon">{{dIcon "comment"}}</span>
                <span class="vrp__action-num">{{if
                    this.commentCount
                    this.commentCount
                    (i18n "video_room.comment")
                  }}</span>
              </button>

              <button
                class="vrp__action {{if this.bookmarked 'is-on'}}"
                type="button"
                {{on "click" this.toggleBookmark}}
              >
                <span class="vrp__action-icon">{{dIcon "star"}}</span>
                <span class="vrp__action-num">{{i18n
                    "video_room.collect"
                  }}</span>
              </button>

              <button
                class="vrp__action"
                type="button"
                {{on "click" this.share}}
              >
                <span class="vrp__action-icon">{{dIcon "share"}}</span>
                <span class="vrp__action-num">{{i18n "video_room.share"}}</span>
              </button>
            </div>
            {{#if this.detail}}
              <div class="vrp__bottom">
                <a
                  class="vrp__author"
                  href={{concat "/u/" this.author}}
                >@{{this.author}}</a>

                {{! 说明用首楼正文（与视频内页一致），不再拿帖子标题顶替 }}
                {{#if this.hasBody}}
                  <div
                    class="vrp__desc {{if this.expanded 'is-expanded'}}"
                    {{didInsert this.measureDesc}}
                    {{didUpdate this.measureDesc this.topicId this.body}}
                  >{{this.body}}</div>

                  {{#if this.canExpand}}
                    <button
                      class="vrp__expand"
                      type="button"
                      {{on "click" this.toggleExpand}}
                    >
                      {{if
                        this.expanded
                        (i18n "video_room.collapse")
                        (i18n "video_room.expand")
                      }}
                    </button>
                  {{/if}}
                {{/if}}

                {{#if this.hasCollection}}
                  <div class="vrp__collection">
                    <span class="vrp__collection-icon">{{dIcon "list"}}</span>
                    <div class="vrp__collection-info">
                      <div class="vrp__collection-title">{{i18n
                          "video_room.collection"
                        }}
                        ·
                        {{this.detail.title}}</div>
                      <div
                        class="vrp__collection-meta"
                      >{{this.collectionMeta}}</div>
                    </div>
                    <div class="vrp__collection-nav">
                      <button
                        class="vrp__collection-btn"
                        type="button"
                        {{on "click" (fn this.stepVideo -1)}}
                      >
                        {{dIcon "chevron-up"}}
                      </button>
                      <button
                        class="vrp__collection-btn"
                        type="button"
                        {{on "click" (fn this.stepVideo 1)}}
                      >
                        {{dIcon "chevron-down"}}
                      </button>
                    </div>
                  </div>
                {{/if}}

                <div class="vrp__meta">{{this.metaLine}}</div>
              </div>
            {{/if}}
          </div>
        </div>

        {{! 站外 iframe（B 站 / YouTube）自己有播放键，我们不再画一个盖在上面。
            站内视频才显示，并且要真的处于暂停状态。 }}
        {{#if this.showCenterPlay}}
          <button
            class="vrp__paused"
            type="button"
            {{on "click" this.togglePlay}}
          >
            {{dIcon "play"}}
          </button>
        {{/if}}

        <div class="vrp__tools">
          <button
            class="vrp__tool-btn"
            title={{i18n "video_room.back"}}
            type="button"
            {{on "click" this.goBack}}
          >
            {{dIcon "arrow-left"}}
          </button>
          <button
            class="vrp__tool-btn"
            title={{i18n "video_room.prev"}}
            type="button"
            {{on "click" (fn this.stepVideo -1)}}
          >
            {{dIcon "arrow-up"}}
          </button>
          <button
            class="vrp__tool-btn"
            title={{i18n "video_room.next"}}
            type="button"
            {{on "click" (fn this.stepVideo 1)}}
          >
            {{dIcon "arrow-down"}}
          </button>
          <button
            class="vrp__tool-btn {{if this.muted 'is-on'}}"
            title={{i18n "video_room.mute"}}
            type="button"
            {{on "click" this.toggleMute}}
          >
            {{dIcon (if this.muted "volume-xmark" "volume-high")}}
          </button>
        </div>

        {{#if this.selectedDanmaku}}
          <div
            class="vrp__dm-menu"
            role="dialog"
            style={{this.danmakuMenuStyle}}
          >
            <div class="vrp__dm-menu-head">
              <span class="vrp__dm-menu-user">{{dIcon
                  "user"
                }}{{this.selectedDanmaku.username}}</span>
              <span class="vrp__dm-menu-time">{{this.selectedDanmakuAt}}</span>
            </div>
            <p class="vrp__dm-menu-text">{{this.selectedDanmaku.body}}</p>

            {{#if (eq this.danmakuSubmenu "report")}}
              <div class="vrp__dm-menu-sub">
                <span class="vrp__dm-menu-hint">{{i18n
                    "video_room.flag_reason"
                  }}</span>
                <div class="vrp__dm-chips">
                  {{#each this.flagReasons as |reason|}}
                    <button
                      class="vrp__dm-chip"
                      data-value={{reason.value}}
                      type="button"
                      {{on "click" this.reportDanmaku}}
                    >
                      {{reason.label}}
                    </button>
                  {{/each}}
                </div>
              </div>
            {{else if (eq this.danmakuSubmenu "delete")}}
              <div class="vrp__dm-menu-sub">
                <span class="vrp__dm-menu-hint">{{i18n
                    "video_room.delete_confirm"
                  }}</span>
                <div class="vrp__dm-chips">
                  <button
                    class="vrp__dm-chip is-danger"
                    type="button"
                    {{on "click" this.deleteDanmaku}}
                  >{{i18n "video_room.delete_yes"}}</button>
                  <button
                    class="vrp__dm-chip"
                    type="button"
                    {{on "click" this.backDanmakuMenu}}
                  >{{i18n "video_room.cancel"}}</button>
                </div>
              </div>
            {{else}}
              <div class="vrp__dm-menu-actions">
                <button
                  class="vrp__dm-menu-action"
                  type="button"
                  {{on "click" this.showDanmakuReport}}
                >
                  {{dIcon "flag"}}<span>{{i18n "video_room.report"}}</span>
                </button>
                {{#if this.selectedDanmaku.can_delete}}
                  <button
                    class="vrp__dm-menu-action is-danger"
                    type="button"
                    {{on "click" this.showDanmakuDelete}}
                  >
                    {{dIcon "trash-can"}}<span>{{i18n
                        "video_room.remove"
                      }}</span>
                  </button>
                {{/if}}
                {{#if this.selectedDanmaku.username}}
                  <button
                    class="vrp__dm-menu-action"
                    type="button"
                    {{on
                      "click"
                      (fn this.blockDanmakuUser this.selectedDanmaku)
                    }}
                  >
                    {{dIcon "ban"}}<span>{{i18n "video_room.block_user"}}</span>
                  </button>
                {{/if}}
                <button
                  class="vrp__dm-menu-action"
                  type="button"
                  {{on "click" this.closeDanmakuMenu}}
                >
                  {{dIcon "xmark"}}<span>{{i18n "video_room.cancel"}}</span>
                </button>
              </div>
            {{/if}}
          </div>
        {{/if}}

        {{#if this.danmakuAvailable}}
          {{#if this.showPalette}}
            <div class="vrp__palette">
              <div class="vrp__panel-title">{{i18n
                  "video_room.danmaku_color"
                }}</div>
              <div class="vrp__palette-grid">
                {{#each this.palette as |value|}}
                  <button
                    class="vrp__swatch
                      {{if (eq value this.color) 'is-selected'}}"
                    style={{this.swatchStyle value}}
                    type="button"
                    {{on "click" (fn this.pickColor value)}}
                  ></button>
                {{/each}}
              </div>
              <div class="vrp__style-row">
                {{#each this.styleOptions as |item|}}
                  <button
                    class="vrp__style-chip
                      {{if (eq item.value this.style) 'is-selected'}}"
                    type="button"
                    {{on "click" (fn this.pickStyle item.value)}}
                  >
                    {{item.label}}
                  </button>
                {{/each}}
              </div>
            </div>
          {{/if}}

          {{#if this.showSettings}}
            <div class="vrp__settings">
              <div class="vrp__panel-title">{{i18n
                  "video_room.danmaku_settings"
                }}</div>

              <div class="vrp__setting-row">
                <span class="vrp__setting-name">{{i18n
                    "video_room.opacity"
                  }}</span>
                <span class="vrp__setting-value">{{this.opacity}}%</span>
              </div>
              <input
                class="vrp__slider"
                max="100"
                min="20"
                type="range"
                value={{this.opacity}}
                {{on "input" this.setOpacity}}
              />

              <div class="vrp__setting-row">
                <span class="vrp__setting-name">{{i18n
                    "video_room.speed"
                  }}</span>
                <span class="vrp__setting-value">{{this.speed}}%</span>
              </div>
              <input
                class="vrp__slider"
                max="200"
                min="50"
                type="range"
                value={{this.speed}}
                {{on "input" this.setSpeed}}
              />

              <div class="vrp__setting-row">
                <span class="vrp__setting-name">{{i18n
                    "video_room.area"
                  }}</span>
              </div>
              <div class="vrp__area-btns">
                {{#each this.areaOptions as |option|}}
                  <button
                    class="vrp__area-btn
                      {{if (eq option.value this.area) 'is-selected'}}"
                    type="button"
                    {{on "click" (fn this.setArea option.value)}}
                  >
                    {{option.label}}
                  </button>
                {{/each}}
              </div>

              <div class="vrp__setting-row">
                <span class="vrp__setting-name">{{i18n
                    "video_room.font"
                  }}</span>
              </div>
              <div class="vrp__area-btns">
                {{#each this.fontOptions as |option|}}
                  <button
                    class="vrp__area-btn
                      {{if (eq option.value this.font) 'is-selected'}}"
                    type="button"
                    {{on "click" (fn this.setFont option.value)}}
                  >
                    {{option.label}}
                  </button>
                {{/each}}
              </div>

              <div class="vrp__setting-row">
                <span class="vrp__setting-name">{{i18n
                    "video_room.filter_title"
                  }}</span>
              </div>
              <div class="vrp__area-btns">
                <button
                  class="vrp__area-btn {{if this.showScroll 'is-selected'}}"
                  type="button"
                  {{on "click" (fn this.toggleType "showScroll")}}
                >{{i18n "video_room.filter_scroll"}}</button>
                <button
                  class="vrp__area-btn {{if this.showTop 'is-selected'}}"
                  type="button"
                  {{on "click" (fn this.toggleType "showTop")}}
                >{{i18n "video_room.filter_top"}}</button>
                <button
                  class="vrp__area-btn {{if this.showBottom 'is-selected'}}"
                  type="button"
                  {{on "click" (fn this.toggleType "showBottom")}}
                >{{i18n "video_room.filter_bottom"}}</button>
                <button
                  class="vrp__area-btn {{if this.showColor 'is-selected'}}"
                  type="button"
                  {{on "click" (fn this.toggleType "showColor")}}
                >{{i18n "video_room.filter_color"}}</button>
              </div>
              <input
                class="vrp__slider vrp__keyword"
                placeholder={{i18n "video_room.filter_keyword"}}
                type="text"
                value={{this.keyword}}
                {{on "input" this.updateKeyword}}
              />
            </div>
          {{/if}}

          <div class="vrp__list-anchor">
            <VideoRoomDanmakuList
              @baseUrl={{this.listBaseUrl}}
              @getCurrentMs={{this.listCurrentMs}}
              @onChanged={{this.loadDanmaku}}
              @onSeek={{this.seekTo}}
              @open={{this.showList}}
              @session={{this.session}}
            />
          </div>

          {{! 进度条用浏览器原生的那一份（在画面底沿），自绘的那条会跟它抢同一行 }}
          <form class="vrp__bar" {{on "submit" this.send}}>
            <button
              class="vrp__dot"
              style={{this.dotStyle}}
              type="button"
              {{on "click" this.togglePalette}}
            ></button>
            <input
              class="vrp__input"
              maxlength={{this.maxLength}}
              placeholder={{i18n "video_room.danmaku_placeholder"}}
              type="text"
              value={{this.draft}}
              {{on "focus" this.requireLogin}}
              {{on "input" this.updateDraft}}
            />
            <button
              class="vrp__send"
              disabled={{not this.canSubmit}}
              type="submit"
            >
              {{i18n "video_room.send"}}
            </button>
            <button
              class="vrp__tool {{if this.showList 'is-on'}}"
              title={{i18n "video_room.danmaku_list"}}
              type="button"
              {{on "click" this.toggleList}}
            >
              {{dIcon "bars"}}
            </button>
            <button
              class="vrp__tool {{if this.showSettings 'is-on'}}"
              title={{i18n "video_room.danmaku_settings"}}
              type="button"
              {{on "click" this.toggleSettings}}
            >
              {{dIcon "gear"}}
            </button>
            <button
              class="vrp__tool {{if this.danmakuOn 'is-on'}}"
              title={{i18n "video_room.danmaku"}}
              type="button"
              {{on "click" this.toggleDanmaku}}
            >
              {{dIcon "comment-dots"}}
            </button>
            <span class="vrp__count">{{this.danmakuCount}}</span>
          </form>
        {{/if}}
      </section>

      <aside class="vrp__right">
        <div class="vrp__tabs">
          <button
            class="vrp__tab {{if (eq this.tab 'recommend') 'is-on'}}"
            type="button"
            {{on "click" (fn this.setTab "recommend")}}
          >
            {{i18n "video_room.tab_recommend"}}
          </button>
          <button
            class="vrp__tab {{if (eq this.tab 'collection') 'is-on'}}"
            type="button"
            {{on "click" (fn this.setTab "collection")}}
          >
            {{i18n "video_room.tab_collection"}}
          </button>
          <button
            class="vrp__tab {{if (eq this.tab 'comments') 'is-on'}}"
            type="button"
            {{on "click" (fn this.setTab "comments")}}
          >
            {{i18n "video_room.tab_comments"}}
          </button>
          <button
            class="vrp__tab {{if (eq this.tab 'author') 'is-on'}}"
            type="button"
            {{on "click" (fn this.setTab "author")}}
          >
            {{i18n "video_room.tab_author"}}
          </button>
        </div>

        <div class="vrp__panel">
          {{#if (eq this.tab "recommend")}}
            {{#each this.topics as |topic|}}
              <button
                class="vrp__item
                  {{if (eq topic.id this.activeTopicId) 'is-on'}}"
                type="button"
                {{on "click" (fn this.switchTopic topic.id)}}
              >
                <span class="vrp__item-cover">
                  <span class="vrp__item-ph">{{dIcon "video"}}</span>
                  {{#if topic.cover}}
                    <img
                      alt=""
                      class="vrp__item-img"
                      loading="lazy"
                      src={{topic.cover}}
                      {{on "error" this.hideBrokenCover}}
                    />
                  {{/if}}
                  {{#if topic.duration}}
                    <span class="vrp__item-dur">{{topic.duration}}</span>
                  {{/if}}
                </span>
                <span class="vrp__item-body">
                  <span class="vrp__item-title">{{topic.title}}</span>
                  <span class="vrp__item-meta">{{topic.username}}
                    ·
                    {{topic.views}}</span>
                </span>
              </button>
            {{/each}}

            {{! 分类一页只给 30 条，滚到底再要下一页 }}
            {{#if this.hasMoreTopics}}
              <button
                class="vrp__more"
                disabled={{this.loadingMore}}
                type="button"
                {{on "click" this.loadMoreTopics}}
              >
                {{i18n "video_room.comments_more"}}
              </button>
            {{/if}}
          {{/if}}

          {{#if (eq this.tab "collection")}}
            {{#each this.episodeLabels as |label index|}}
              <button
                class="vrp__item vrp__item--episode
                  {{if (eq index this.videoIndex) 'is-on'}}"
                type="button"
                {{on "click" (fn this.switchVideo index)}}
              >
                <span class="vrp__item-body">
                  <span class="vrp__item-title">{{label}}</span>
                </span>
              </button>
            {{else}}
              <div class="vrp__empty">{{i18n "video_room.no_collection"}}</div>
            {{/each}}
          {{/if}}

          {{#if (eq this.tab "comments")}}
            {{#if this.topicId}}
              <VideoRoomComments
                @openTopic={{this.openTopicPage}}
                @slug={{this.detail.slug}}
                @topicId={{this.topicId}}
              />
            {{/if}}
          {{/if}}

          {{#if (eq this.tab "author")}}
            {{#each this.authorTopics as |topic|}}
              <button
                class="vrp__item"
                type="button"
                {{on "click" (fn this.switchTopic topic.id)}}
              >
                <span class="vrp__item-body">
                  <span class="vrp__item-title">{{topic.title}}</span>
                </span>
              </button>
            {{else}}
              <div class="vrp__empty">{{i18n "video_room.no_video"}}</div>
            {{/each}}
          {{/if}}
        </div>
      </aside>
    </div>
  </template>
}
