/* eslint-disable ember/template-no-invalid-interactive -- 整屏手势 / 点击关闭遮罩：这些元素不是按钮，role=button 会让读屏把整块画面读成按钮，比禁用本条规则更糟。*/
import Component from "@glimmer/component";
import { cached, tracked } from "@glimmer/tracking";
import { concat } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import willDestroy from "@ember/render-modifiers/modifiers/will-destroy";
import { scheduleOnce } from "@ember/runloop";
import { service } from "@ember/service";
import { trustHTML } from "@ember/template";
import { modifier } from "ember-modifier";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { nativeShare } from "discourse/lib/pwa-utils";
import { clipboardCopy } from "discourse/lib/utilities";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import DanmakuLayer from "../lib/danmaku-layer.js";
import {
  fontScaleOf,
  loadDanmakuPrefs,
  saveDanmakuPrefs,
} from "../lib/danmaku-prefs.js";
import DanmakuSession from "../lib/danmaku-session.js";
import { toggleFollow, toggleLike } from "../lib/post-actions.js";
import { primeTopicCache } from "../lib/room-comments.js";
import mapTopics, { mapEpisodes } from "../lib/topic-list.js";
import { reportVideoDuration } from "../lib/video-meta.js";
import { createPlayer } from "../lib/video-player.js";
import videoSources from "../lib/video-sources.js";
import {
  DEFAULT_ASPECT,
  ratioOf,
  resolveYoutubeAspect,
} from "../lib/youtube-aspect.js";
import VideoRoomActionRail from "./video-room-action-rail.gjs";
import VideoRoomCollectionSheet from "./video-room-collection-sheet.gjs";
import VideoRoomDanmakuMenu from "./video-room-danmaku-menu.gjs";
import VideoRoomDanmakuPanel from "./video-room-danmaku-panel.gjs";
import VideoRoomDetailSheet from "./video-room-detail-sheet.gjs";

const LIKE_ACTION = 2;

const TICK_MS = 100;

/**
 * 沉浸式视频页：一屏一支，上下滑动换下一支，手机主用。
 *
 * 版式照 LightSNS 的手机视频页：画面铺满一屏、右侧竖排互动栏、底部作者行与说明、
 * 合集入口条、底部弹幕输入条、弹幕发送面板从底部升起。
 * 只接当前这一屏：不是当前屏的视频不加载、不挂弹幕，滑过去就停。
 *
 * 大块内容已经拆成子组件（只负责画，状态留在这一层）：
 *   VideoRoomActionRail        右侧竖排互动栏
 *   VideoRoomDetailSheet       详情抽屉（含下拉关闭手势）
 *   VideoRoomCollectionSheet   合集抽屉
 *   VideoRoomDanmakuList       弹幕列表（本来就有）
 *
 * 换屏相关的状态（currentIndex / detail / videos / session）都留在这里，
 * 因为「滑过去就停」要求它们与滚动位置严格同步；把它们下放到每一屏，
 * 就会出现 20 多屏各存一份 /t/<id>.json 的局面。
 */
export default class VideoRoomImmersive extends Component {
  @service siteSettings;
  @service currentUser;
  @service router;
  @service modal;
  @service capabilities;
  @service messageBus;
  @service dialog;

  @tracked currentIndex = 0;
  @tracked extraSlides = [];
  @tracked moreUrl = null;
  @tracked loadingMore = false;
  @tracked videos = [];
  @tracked slideVideoIndex = 0;
  @tracked detail = null;
  @tracked firstPost = null;
  @tracked danmakuRows = [];
  @tracked draft = "";
  @tracked sheetOpen = false;
  @tracked collectionOpen = false;
  @tracked detailOpen = false;
  @tracked slideReady = false;
  @tracked sending = false;
  @tracked canSend = false;
  @tracked canColor = false;
  @tracked style = "scroll";
  @tracked color = "#ffffff";
  @tracked palette = ["#ffffff"];
  @tracked opacity = 100;
  @tracked speed = 100;
  @tracked area = 1;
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
  @tracked expanded = false;
  @tracked danmakuOn = true;
  @tracked noVideo = false;
  @tracked inputFocused = false;
  @tracked theater = false;
  @tracked fsActive = false;
  @tracked playBlocked = false;

  @tracked selectedDanmaku = null;
  @tracked danmakuMenuAt = { left: 0, top: 0 };
  @tracked aspect = DEFAULT_ASPECT;
  // 必须 @tracked：弹幕列表用 {{didUpdate this.updateSession @session ...}} 监听它。
  // 滑屏时 #ensureSession 会换一个新的 DanmakuSession，不 tracked 的话模板收不到，
  // didUpdate 不会跑，列表就一直挂着上一屏的 snapshot（表现为「滑着滑着列表空了」）。
  @tracked session = null;
  // 列表组件挂载时注册上来的「定位 / 重试」入口。顶栏那颗按钮调它。
  // 不复制一份实现，只转发 —— 列表内部的定位与重试逻辑一行没动。
  listControls = null;
  player = null;
  slideCache = new Map();
  prefetching = null;

  layer = null;

  track = null;
  intervalId = null;
  lastMs = -1;
  popHandler = null;

  /**
   * 跨域 iframe 上的纵向拖动由这一层自己接管：iframe 不会把触摸事件传给父页，
   * 外面那层滚动容器就收不到，表现是「点了画面才滑得动」。
   *
   * 只接管纵向；一开始就横向移动（拖进度条）的直接放行，不拦。
   *
   * 滚动本身不归我们管：轨道上就是浏览器原生 scroll-snap
   * （y mandatory + 每屏 scroll-snap-align: start），阈值与惯性由浏览器算，
   * 跟 YouTube Shorts 与 GitHub 上那些 TikTok 式实现一致。
   *
   * 这里只处理一件原生做不了的事：手指落在跨域 iframe（YouTube / B 站）上时，
   * 手指事件被 iframe 吞掉，父页收不到滚动。做法同 swipefeed 的 controlled 分支：
   * 按住那一段把轨道 snapType 临时设成 none 并自己挪 scrollTop，
   * 松手立刻把 y mandatory 还回去，由浏览器完成吸附与落位。
   *
   * 站内 <video> 的屏完全不管：原生滚动 + 原生吸附，一点 JS 都不介入。
   */
  stageGestures = modifier((element) => {
    const trackEl = () => element.closest(".vr-immersive__track") || this.track;
    // 只有 iframe 屏需要接管（站内 <video> 有 src，交还给浏览器）。
    const needsManualScroll = () => !this.currentVideo?.src;

    const onStart = (event) => {
      const scroller = trackEl();
      if (!scroller || !needsManualScroll()) {
        return;
      }
      const touch = event.touches?.[0];
      this.#startY = touch?.clientY ?? null;
      this.#startX = touch?.clientX ?? null;
      this.#dir = null;
      this.#startTop = scroller.scrollTop;
    };

    const onMove = (event) => {
      if (this.#startY == null) {
        return;
      }
      const scroller = trackEl();
      const touch = event.touches?.[0];
      if (!scroller || !touch) {
        return;
      }
      const dy = touch.clientY - this.#startY;
      const dx = touch.clientX - this.#startX;

      // 先判方向：横向是拖进度条，直接放行
      if (this.#dir === null) {
        if (Math.abs(dx) > 12 && Math.abs(dx) > Math.abs(dy)) {
          this.#dir = "x";
          return;
        }
        if (Math.abs(dy) > 6) {
          this.#dir = "y";
          // 一旦确认是纵向拖动，才把吸附临时关掉：按住期间浏览器不会中途吸走。
          scroller.style.scrollSnapType = "none";
        }
      }
      if (this.#dir !== "y") {
        return;
      }
      if (event.cancelable) {
        event.preventDefault();
      }
      const max = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
      scroller.scrollTop = Math.max(0, Math.min(max, this.#startTop - dy));
    };

    // 松手立刻把吸附还回去：落位与阈值由浏览器算（也就是它本来那套手感）。
    const release = () => {
      const scroller = trackEl();
      this.#startY = null;
      this.#startX = null;
      this.#dir = null;
      if (scroller) {
        scroller.style.scrollSnapType = "";
      }
    };

    element.addEventListener("touchstart", onStart, { passive: true });
    element.addEventListener("touchmove", onMove, { passive: false });
    element.addEventListener("touchend", release, { passive: true });
    element.addEventListener("touchcancel", release, { passive: true });

    return () => {
      element.removeEventListener("touchstart", onStart);
      element.removeEventListener("touchmove", onMove);
      element.removeEventListener("touchend", release);
      element.removeEventListener("touchcancel", release);
      const scroller = trackEl();
      if (scroller) {
        scroller.style.scrollSnapType = "";
      }
    };
  });

  /**
   * Esc 关面板。
   *
   * 这里有三个独立的面板，各自一个状态位，不是一个 isOpen：
   *   detailOpen      详情（点标题打开）
   *   collectionOpen  合集列表
   *   sheetOpen       弹幕面板
   * 只判 sheetOpen 的话，合集和详情按 Esc 完全没反应（实测确认）。
   * 按「最后打开的最先关」的顺序退，一次只关一层。
   */
  escToClose = modifier((element) => {
    const onKey = (event) => {
      if (event.key !== "Escape") {
        return;
      }
      if (this.detailOpen) {
        this.closeDetail();
      } else if (this.collectionOpen) {
        this.closeCollection();
      } else if (this.sheetOpen) {
        this.closeSheet();
      }
    };

    const doc = element.ownerDocument;
    doc.addEventListener("keydown", onKey);
    return () => doc.removeEventListener("keydown", onKey);
  });

  // 这一屏播放器是跨域 iframe（B 站 / YouTube）时，手指拖在画面上会被 iframe 吃掉，
  // 外面那层轨道收不到滚动。手势字段只服务 stageGestures，与面板的下拉关闭分开。
  #startY = null;
  #startX = null;
  #startTop = 0;
  #dir = null;
  #swapTimer = null;
  #firstLoadDone = false;
  #fsHandler = null;
  #restoreTimer = null;
  #pausedByInput = false;
  // 每次换屏 / 换集自增：异步取回的比例不能落到已经换走的屏上
  #aspectToken = 0;
  #playTimer = null;
  #enterTimer = null;

  constructor(owner, args) {
    super(owner, args);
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
  }

  get aspectStyle() {
    return trustHTML(
      `--vr-aspect: ${this.aspect}; --vr-ratio: ${ratioOf(this.aspect)};`
    );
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

  get fsOn() {
    return this.fsActive || this.theater;
  }

  // 用 cached 而不是每次新建数组：slides 在模板里被 each 遍历，
  // 每次 getter 都返回新数组会让整条轨道整体重渲染。
  @cached
  get slides() {
    return [...(this.args.model?.slides || []), ...this.extraSlides];
  }

  get nextSlidesUrl() {
    return this.moreUrl || this.args.model?.moreUrl || null;
  }

  get slide() {
    return this.slides[this.currentIndex] || null;
  }

  get currentVideo() {
    return this.videos[this.slideVideoIndex] || null;
  }

  get hasCollection() {
    return this.videos.length > 1;
  }

  get collectionMeta() {
    return this.slideVideoIndex + 1 + "/" + this.videos.length;
  }

  get topicTitle() {
    return (this.slide?.title || "").trim();
  }

  // 合集抽屉要画的东西：序号 / 标题 / 封面 / 平台 / 当前项。
  //
  // 封面优先用这一集自己的（服务端按集给的 cover），没有才留空让模板画占位：
  // 一屏 4 集都显示同一张图的话，等于没有封面。
  get episodeItems() {
    const fallback = this.topicTitle || i18n("video_room.episode");
    return this.videos.map((video, index) => {
      const own = typeof video?.title === "string" ? video.title.trim() : "";
      return {
        index,
        no: index + 1,
        title: own || fallback,
        cover: video?.cover || null,
        platform:
          video?.kind === "bilibili"
            ? i18n("video_room.platform_bilibili")
            : video?.kind === "youtube"
              ? i18n("video_room.platform_youtube")
              : i18n("video_room.local_video"),
        active: index === this.slideVideoIndex,
      };
    });
  }

  // 「更多视频」要画的那份：除自己之外的全部，前 N 条由子组件自己截。
  get otherSlides() {
    return this.slides
      .map((slide, index) => ({ ...slide, index }))
      .filter((item) => item.index !== this.currentIndex);
  }

  get maxLength() {
    return this.siteSettings.video_room_danmaku_max_length;
  }

  get styleOptions() {
    return [
      { value: "scroll", label: i18n("video_room.style_scroll") },
      { value: "top", label: i18n("video_room.style_top") },
      { value: "bottom", label: i18n("video_room.style_bottom") },
    ];
  }

  get canSubmit() {
    return this.canSend && !this.sending && this.draft.trim().length > 0;
  }

  // 以下三个都先用列表（/c/<id>.json）里已有的数据画，
  // /t/<id>.json 回来之前互动栏就已经是完整的，切换时不会再空半天。
  get author() {
    return (
      this.detail?.details?.created_by?.username ||
      this.slide?.author?.username ||
      null
    );
  }

  get creator() {
    return this.detail?.details?.created_by || this.slide?.author || null;
  }

  get canLike() {
    const post = this.firstPost;
    if (!this.currentUser || !post || !post.user_id) {
      return true;
    }
    return post.user_id !== this.currentUser.id;
  }

  get likeCountView() {
    if (this.likeCount) {
      return this.likeCount;
    }
    return this.slide?.likes || 0;
  }

  get commentCount() {
    if (this.detail?.posts_count) {
      return Math.max(0, this.detail.posts_count - 1);
    }
    return this.slide?.replies || 0;
  }

  get topicPath() {
    const slide = this.slide;
    return slide ? "/t/" + slide.slug + "/" + slide.id : null;
  }

  get metaLine() {
    const created = this.detail?.created_at || this.slide?.createdAt;
    if (!created) {
      return "";
    }
    const date = new Date(created);
    const pad = (n) => String(n).padStart(2, "0");
    return (
      date.getFullYear() +
      "-" +
      pad(date.getMonth() + 1) +
      "-" +
      pad(date.getDate()) +
      " · " +
      (this.detail?.views || 0) +
      " " +
      i18n("video_room.views")
    );
  }

  // B 站外链读不到播放进度，弹幕无法按进度出、也记不了时间点，
  // 所以整个弹幕入口（动作栏那颗 + 面板）在 B 站不显示。
  get danmakuAvailable() {
    return this.currentVideo?.kind !== "bilibili";
  }

  get danmakuCount() {
    // 先读 tracked 的 danmakuRows，保证 session 加载出新行时模板会重算。
    const loaded = this.danmakuRows.length;
    return this.session?.totalCount ?? loaded;
  }

  // 测试用：暂时不渲染透明区，让 B 站自带的键直接接收点击。
  get showFullscreenButton() {
    return false;
  }

  get danmakuListBaseUrl() {
    return "/video-room/danmaku/" + this.slide?.id + "/" + this.slideVideoIndex;
  }

  get selectedDanmakuAt() {
    if (!this.selectedDanmaku) {
      return "";
    }
    const ms = this.selectedDanmaku.at_ms || 0;
    const total = Math.max(0, Math.round(ms / 1000));
    return Math.floor(total / 60) + ":" + String(total % 60).padStart(2, "0");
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

  // 底部那一行说明：从首楼正文里取纯文本当一行摘要用。
  // 全文在详情面板里按 HTML 渲染（正文由服务端给，与视频内页一致）。
  @cached
  get excerptText() {
    const raw = this.slide?.body || this.slide?.excerpt;
    if (!raw) {
      return null;
    }
    const doc = new DOMParser().parseFromString(raw, "text/html");
    const text = doc.body.textContent.replace(/\s+/g, " ").trim();
    return text || null;
  }

  get dotStyle() {
    return trustHTML(`background-color: ${this.color};`);
  }

  // 滑到倒数第二屏时把下一页接上，不让用户撞到尽头。
  maybeLoadMore() {
    if (!this.nextSlidesUrl || this.loadingMore) {
      return;
    }
    if (this.currentIndex < this.slides.length - 2) {
      return;
    }
    this.loadMoreSlides();
  }

  async loadMoreSlides() {
    const url = this.nextSlidesUrl;
    if (!url || this.loadingMore) {
      return;
    }
    this.loadingMore = true;
    try {
      const payload = await ajax(url);
      const fresh = mapTopics(payload, {
        withExcerpt: true,
        allowedHosts: this.siteSettings.video_room_allowed_video_hosts,
      });
      const known = new Set(this.slides.map((slide) => slide.id));
      this.extraSlides = [
        ...this.extraSlides,
        ...fresh.filter((slide) => !known.has(slide.id)),
      ];
      this.moreUrl = payload.topic_list?.more_topics_url || null;
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.loadingMore = false;
    }
  }

  @action
  captureTrack(element) {
    this.track = element;

    // ?topic= 指定的那一帖要占住首屏：先把它所在的下标滚到位，再装这一屏。
    const target = this.args.model?.initialTopic;
    const index = target
      ? this.slides.findIndex((slide) => slide.id === target)
      : 0;
    this.currentIndex = index > 0 ? index : 0;

    // 慢设备上 didInsert 这一刻轨道可能还没量到高度（clientHeight 是 0），
    // 那样 scrollTop 会被算成 0，人明明从第 8 帖进来却落在第 1 屏。
    // 所以这里重试到「高度有了 + 滚动位置对上了」为止（最多 1.5 秒）。
    if (index > 0) {
      this.#restoreIndex(element, index);
    }

    // 首屏没有滚动事件，挂上来就先把自己那一屏装好。
    this.loadSlide();

    // 浏览器返回：落回「当前这一支」的帖子内页，而不是进来之前那一页。
    this.popHandler = () => {
      this.removePopHandler();
      this.leaveToTopic();
    };
    window.addEventListener("popstate", this.popHandler);
    // 只在前面没有任何站内历史时才垫一条（例如直接打开这个地址、刷新）。
    // 平时不垫：多垫一条会让历史里留下两个沉浸页条目，
    // 从内页再按返回就又弹回沉浸页——那正是要修掉的行为。
    if (window.history.length <= 1) {
      window.history.pushState(
        { videoRoomImmersive: true },
        "",
        window.location.href
      );
    }
  }

  removePopHandler() {
    if (this.popHandler) {
      window.removeEventListener("popstate", this.popHandler);
      this.popHandler = null;
    }
  }

  /** 竖滑：等滚动停稳（落在一整屏上）之后再换当前屏。 */
  @action
  onScroll() {
    if (!this.track) {
      return;
    }

    // 手指按住时不换屏：这时画面正跟着手走，换了会把这一屏内容拆掉。
    if (this.#startY != null) {
      return;
    }

    window.clearTimeout(this.#swapTimer);
    this.#swapTimer = window.setTimeout(() => this.#settleIndex(), 120);
    this.maybeLoadMore();
  }

  @action
  async loadSlide() {
    const wasFirstLoad = !this.#firstLoadDone;
    this.slideReady = false;
    this.#syncAspect();
    this.stopTicking();
    this.layer?.clear();
    // 首屏若地址里带了 ?v=N（从某集进来 / 刷新），落到那一集；之后换屏照常从第 1 集起。
    this.slideVideoIndex = wasFirstLoad
      ? Number(this.args.model?.initialVideoIndex) || 0
      : 0;
    // 集数已经重置了，地址栏也要跟着改：#applyIndex 在换屏时
    // 先 syncUrl 再 loadSlide，那一次写进去的还是上一屏的 v=N，
    // 不改的话滑到新的一屏地址里会留着不属于它的集数。
    this.syncUrl();
    this.#firstLoadDone = true;
    this.danmakuRows = [];
    this.expanded = false;
    this.lastMs = -1;
    this.#teardownPlayer();
    this.noVideo = false;

    const slide = this.slide;
    if (!slide) {
      this.videos = [];
      this.detail = null;
      this.firstPost = null;
      this.slideReady = true;
      return;
    }

    // 先把数据取回来再一次性换上去：中途不把 videos/detail 清空，
    // 否则右侧互动栏（头像、喜欢、评论数）会先消失再出现，看着就是闪一下。
    const hit = this.slideCache.get(slide.id);
    if (hit) {
      this.#applySlideData(hit);
      // #applySlideData 只改状态，视频节点要等这一轮渲染后才换成新 src。
      // 这里直接 remount 会拿到还没有 src 的旧节点，刷新首屏因此黑屏。
      this.#loadDanmakuInBackground();
      this.prefetchNeighbours();
      return;
    }

    // 列表里已经带了分集（服务端按集给的），先用它把合集入口画出来；
    // /t/<id>.json 回来之后再覆盖成更完整的那一份。
    this.videos = slide.episodes || [];
    this.detail = null;
    this.firstPost = null;
    this.readPostState();

    const data = await ajax("/t/" + slide.id + ".json");
    if (this.destroyed || this.slide?.id !== slide.id) {
      // 请求还在飞的时候用户已经滑走了：这份数据只能进缓存，不能落到当前屏
      this.slideCache.set(slide.id, this.#payloadOf(data));
      return;
    }

    // 把这一份交给核心的 PreloadStore：评论面板随后会用同一份数据
    // （loadTopicView 先查 topic_<id>），不会为了开评论再拉一遍。
    primeTopicCache(slide.id, data);
    const payload = this.#payloadOf(data);
    this.slideCache.set(slide.id, payload);
    this.#applySlideData(payload);

    // 换屏后自己重挂播放器；实际挂载点在同一轮渲染之后。
    this.#loadDanmakuInBackground();
    this.prefetchNeighbours();
  }

  // 预取当前屏前后各一屏：滑过去时 detail 与视频清单已经在手里，
  // 不会再等 /t/<id>.json（LightSNS 就是一次性把整批数据取回来的）。
  prefetchNeighbours() {
    if (!this.prefetching) {
      this.prefetching = new Set();
    }
    [this.currentIndex - 1, this.currentIndex + 1].forEach((index) => {
      const slide = this.slides[index];
      if (
        !slide ||
        this.slideCache.has(slide.id) ||
        this.prefetching.has(slide.id)
      ) {
        return;
      }
      this.prefetching.add(slide.id);
      ajax("/t/" + slide.id + ".json")
        .then((data) => {
          if (this.destroyed) {
            return;
          }
          // 预取的这一份也拨给评论区，滑到那一屏时开评论同样不重拉。
          primeTopicCache(slide.id, data);
          this.slideCache.set(slide.id, this.#payloadOf(data));
        })
        .catch(() => {})
        .finally(() => this.prefetching?.delete(slide.id));
    });
  }

  readPostState() {
    const summary = (this.firstPost?.actions_summary || []).find(
      (row) => row.id === LIKE_ACTION
    );
    this.liked = !!summary?.acted;
    this.likeCount = summary?.count ?? this.detail?.like_count ?? 0;
    // 只看首楼自己那一条的收藏状态：topic 级 bookmarked 会在任一回复被收藏时也变 true，
    // 那会让「收藏」看着像跟回复绑在一起。
    this.bookmarked = !!this.firstPost?.bookmarked;
    this.following = (this.detail?.notification_level || 1) >= 2;
  }

  @action
  async switchVideo(index, event) {
    event?.stopPropagation?.();
    if (index === this.slideVideoIndex || !this.videos[index]) {
      this.collectionOpen = false;
      return;
    }
    // 选完一集就把合集面板收起来，不然画面被面板挡着
    this.collectionOpen = false;

    this.layer?.clear();
    this.lastMs = -1;
    // 先把旧的播放元素摘掉：换集时新旧 <video> 会同时存在一帧，
    // 旧的那帧封面就会闪一下。
    this.#teardownPlayer();
    this.stopTicking();
    // 换集后旧输入框已经不在，暂停标记也要跟着清，不然下一集永远停在原地
    this.inputFocused = false;
    this.#pausedByInput = false;
    this.slideVideoIndex = index;
    this.danmakuRows = [];
    this.syncUrl();
    // 摘掉旧的之后必须马上装新的，不然这一集没有播放器
    this.#remountPlayer();
    await this.loadDanmaku();
  }

  // 地址栏跟着当前这一屏 / 这一集走：刷新后能回到同一支，后退也能落到它的内页。
  syncUrl() {
    if (typeof window === "undefined") {
      return;
    }
    const slide = this.slide;
    if (!slide) {
      return;
    }
    const params = new URLSearchParams();
    params.set("topic", String(slide.id));
    if (this.slideVideoIndex > 0) {
      params.set("v", String(this.slideVideoIndex));
    }
    window.history.replaceState(null, "", "?" + params.toString());
    this.#rememberExitTarget(slide);
  }

  // 列表里删完 / 举报完要重新拉一遍，面板里的行才会跟着变
  @action
  async reloadDanmaku() {
    await this.loadDanmaku();
  }

  @action
  async loadDanmaku() {
    const slide = this.slide;
    if (!slide) {
      return;
    }

    // B 站那屏不拉弹幕：没有时间源，拉回来也只是存着没人用。
    // 以前每滑到一屏 B 站就多发一次请求，并且白建一层 canvas。
    if (!this.danmakuAvailable) {
      return;
    }

    this.#ensureSession(slide.id, this.slideVideoIndex);
    await this.session.load();
  }

  // B 站自带那颗「全屏」在它自己的 iframe 里（跨域点不到），而且它只会把自家网页
  // 挪一挪，等于没用。这里贴一块透明命中区盖住它，点击时对 **舞台盒子** 调全屏
  // （同源，能做：浏览器把盒子铺满整屏、没有地址栏；而且全屏后我们这块命中区还在，
  // 再点一下就能退出——对 iframe 调全屏做不到，父页那一层会被盖住）。
  // 做法与音乐播放器一致：同一块区域就是开关，不另画退出键。
  @action
  async toggleFullscreen(event) {
    event?.preventDefault?.();
    event?.stopPropagation?.();

    // 任何一种全屏状态（系统 / CSS 兜底）都一次点掉
    if (this.theater || this.fsActive || document.fullscreenElement) {
      this.theater = false;
      this.fsActive = false;
      try {
        if (document.fullscreenElement) {
          await document.exitFullscreen();
        } else if (
          document.webkitFullscreenElement &&
          document.webkitExitFullscreen
        ) {
          document.webkitExitFullscreen();
        }
      } catch {
        // 退出被拒时靠状态收尾
      }
      return;
    }

    // registerStage 存进来的就是舞台本身，不能在里面再 query 一次
    const stage = this.element?.classList?.contains("vr-immersive__stage")
      ? this.element
      : this.element?.querySelector(".vr-immersive__stage");
    if (!stage) {
      return;
    }

    const request = stage.requestFullscreen || stage.webkitRequestFullscreen;
    if (request) {
      try {
        await request.call(stage);
        this.fsActive = !!document.fullscreenElement;
        return;
      } catch {
        // iOS 等不支持元素全屏：落到 CSS 铺满
      }
    }
    this.theater = true;
  }

  // Esc / 系统手势退出后把状态收回来
  @action
  syncFullscreenState() {
    this.fsActive = !!document.fullscreenElement;
    if (!this.fsActive) {
      this.theater = false;
    }
  }

  @action
  registerStage(element) {
    this.element = element;
    this.#fsHandler ||= () => this.syncFullscreenState();
    document.addEventListener("fullscreenchange", this.#fsHandler);
    document.addEventListener("webkitfullscreenchange", this.#fsHandler);
  }

  // 跨域 iframe 元素本身。全屏只能对它调：跨域只挡「读里面的 DOM」，
  // 不挡「对这个 iframe 元素 requestFullscreen」。
  @action
  registerFrame(element) {
    this.frame = element;
    this.videoElement = null;
    this.youtubeHostElement = null;
    this.#mountPlayer(() =>
      this.#playerFor(this.currentVideo, { iframe: element })
    );
  }

  @action
  registerVideo(element) {
    // 存下这个元素：换集时要靠它重新挂播放器，
    // 而 didInsert 只在节点重新插入时才触发，换集不会触发。
    this.videoElement = element;
    this.youtubeHostElement = null;
    const apply = () => {
      if (element.videoWidth && element.videoHeight) {
        this.aspect = element.videoWidth + " / " + element.videoHeight;
      }
      // 站内视频的真实时长只有这里能拿到：回传给服务端存下来，
      // 列表卡片与合集抽屉下次直接显示。跨域 iframe 走不到这段。
      reportVideoDuration(this.slide?.id, element);
    };
    element.addEventListener("loadedmetadata", apply);
    apply();
    this.#mountPlayer(() =>
      this.#playerFor(this.currentVideo, { videoElement: element })
    );
  }

  // YouTube 屏：官方 IFrame API 在这个空 div 里自己建播放器，
  // 进度和播放状态由它给，弹幕才能按真实时间上屏、点输入框才能暂停。
  @action
  registerYoutubeHost(element) {
    this.youtubeHostElement = element;
    this.videoElement = null;
    this.#syncAspect();
    this.#mountPlayer(() =>
      this.#playerFor(this.currentVideo, { youtubeHost: element })
    );
    this.#refineYoutubeAspect();
  }

  @action
  registerLayer(element) {
    this.layerElement = element;
    this.layer?.destroy();
    this.layer = null;

    // B 站那屏没有时间源（跨域 iframe 读不到进度），弹幕既不能按进度出、
    // 也记不了时间点。不建层：省掉一块 canvas、一个每 100ms 的绘制循环。
    // 新节点依旧会触发这里，所以从别的屏滑过来时旧层已经在上面 destroy 了，
    // 不会留一个还在 tick 的旧实例。
    if (!this.danmakuAvailable) {
      return;
    }

    // 与视频内页同一套：容器监听 + 坐标反查；跨域 iframe 不挂，走弹幕列表。
    this.layer = new DanmakuLayer(element, {
      interactive: !(this.currentVideo && this.currentVideo.embed),
    });
    this.layer.onItemClick = this.openDanmakuMenu;
    this.#applyDanmakuPrefs();
    this.layer.setQueue(this.danmakuRows);
  }

  // 点一条弹幕：弹动作菜单（举报 / 删除）。手机上面板从底部升起更好按，
  // 但这里沿用同一套（浮在画面内的卡片），与桌面保持一致。
  @action
  openDanmakuMenu(row, event) {
    const layer = this.layerElement;
    if (!layer || !row) {
      return;
    }
    // 菜单是舞台里的绝对定位子元素，而弹幕的 rect 是视口坐标：
    // 先减掉舞台原点，否则菜单会跑到画面外的黑边里。
    const layerRect = layer.getBoundingClientRect();
    const rect = event?.currentTarget?.getBoundingClientRect?.();
    const width = 240;
    const height = 168;
    const centerX = rect
      ? rect.x - layerRect.x + rect.width / 2
      : layerRect.width / 2;
    const rawTop = rect ? rect.y - layerRect.y + rect.height + 8 : 8;
    const left = Math.min(
      Math.max(8, centerX - width / 2),
      Math.max(8, layerRect.width - width - 8)
    );
    const top = Math.min(
      Math.max(8, rawTop),
      Math.max(8, layerRect.height - height - 8)
    );
    this.danmakuMenuAt = { left, top };
    this.selectedDanmaku = row;
    if (this.player?.playing) {
      this.player.pause();
    }
  }

  @action
  closeDanmakuMenu() {
    this.selectedDanmaku = null;
  }

  @action
  async reportDanmaku(reason) {
    const row = this.selectedDanmaku;
    if (!row || !this.session) {
      return;
    }
    const ok = await this.session.flag(row, reason || "");
    if (ok) {
      this.closeDanmakuMenu();
    }
  }

  @action
  async deleteDanmaku() {
    const row = this.selectedDanmaku;
    if (!row || !this.session) {
      return;
    }
    const ok = await this.session.remove(row);
    if (ok) {
      this.closeDanmakuMenu();
    }
  }

  /**
   * 组件销毁时的全部清理。
   *
   * 逐项对照「谁在什么地方挂过东西」：
   *   popHandler            window.popstate（captureTrack 里挂的）
   *   #fsHandler            document.fullscreenchange / webkitfullscreenchange
   *   #swapTimer            scroll 停稳判定的 setTimeout
   *   #restoreTimer         首屏定位的 setTimeout
   *   intervalId            弹幕 tick 的 setInterval
   *   session               MessageBus 订阅（DanmakuSession#destroy 里退订）
   *   layer                 canvas + 画面上的鼠标监听 + rAF 循环
   *   player                播放器（YouTube postMessage、video 监听）
   *   prefetching           还在飞的预取请求（回调里判 destroyed）
   *   slideCache            最多几十份 /t/<id>.json，一起放掉
   *
   * 子组件（详情 / 合集 / 动作栏）的监听由各自的 modifier 清理函数负责，
   * 到这里时它们的 DOM 已经摘掉，不用父组件代为注销。
   */
  @action
  teardown() {
    this.destroyed = true;
    this.removePopHandler();

    if (this.#fsHandler) {
      document.removeEventListener("fullscreenchange", this.#fsHandler);
      document.removeEventListener("webkitfullscreenchange", this.#fsHandler);
      this.#fsHandler = null;
    }

    window.clearTimeout(this.#swapTimer);
    this.#swapTimer = null;
    window.clearTimeout(this.#restoreTimer);
    this.#restoreTimer = null;
    window.clearTimeout(this.#playTimer);
    this.#playTimer = null;
    window.clearTimeout(this.#enterTimer);
    this.#enterTimer = null;

    this.stopTicking();
    this.session?.destroy();
    this.session = null;
    this.layer?.destroy();
    this.layer = null;
    this.#teardownPlayer();

    this.prefetching?.clear();
    this.prefetching = null;
    this.slideCache.clear();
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
    // B 站那屏没有层：不要每秒去算 range 和重绘。
    // 换集时（同一屏从 YouTube 换到 B 站）模板会拿掉那层 div，但
    // this.layer 仍指着已经摘掉的旧 canvas，这里一并挡掉。
    if (!this.layer || !this.danmakuAvailable) {
      return;
    }

    const player = this.player;
    if (!player?.ready) {
      return;
    }
    const ms = Math.round(player.currentTime * 1000);
    this.session?.ensureRange(ms, ms + 60000).catch(() => {});
    const playing = player.playing;

    // 没在播就不喂时间：否则页面一加载就是第 0 秒，0 秒那批会直接上屏。
    if (!playing) {
      this.lastMs = ms;
      return;
    }
    if (ms === this.lastMs) {
      return;
    }
    this.lastMs = ms;
    this.layer.tick(ms);
  }

  // 五颗动作：全部走 Discourse 自己的接口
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
    if (!this.canLike) {
      return;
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

    try {
      if (this.bookmarked) {
        const existing = this.firstPost?.bookmark_id;
        if (existing) {
          await ajax("/bookmarks/" + existing + ".json", { type: "DELETE" });
        }
        this.bookmarked = false;
      } else {
        const result = await ajax("/bookmarks.json", {
          type: "POST",
          data: { bookmarkable_id: postId, bookmarkable_type: "Post" },
        });
        if (this.firstPost) {
          this.firstPost.bookmark_id = result?.id;
        }
        this.bookmarked = true;
      }
    } catch (error) {
      popupAjaxError(error);
    }
  }

  // 评论键弹评论面板：内容与视频页的「评论」tab 是同一个组件（核心帖子卡片）
  @action
  async openComments(event) {
    event?.stopPropagation();
    const slide = this.slide;
    if (!slide) {
      return;
    }
    // 只有「弹幕」那颗要暂停（发送面板要定时间点），评论区不打断播放。
    //
    // import() 的参数必须写成字符串字面量：提成变量之后打包器解析不了，
    // 运行时会去请求 /assets/js/plugins/video-room-comments-modal.gjs 这种不存在的地址，
    // 面板就永远弹不出来（实测 Failed to fetch dynamically imported module）。
    const mod = await import("./video-room-comments-modal.gjs");
    this.modal.show(mod.default, {
      model: {
        topicId: slide.id,
        slug: slide.slug,
        title:
          i18n("video_room.comments_title") + " " + (this.commentCount || 0),
      },
    });
  }

  @action
  async toggleFollow(event) {
    event?.preventDefault();
    event?.stopPropagation();
    if (!this.currentUser) {
      return this.router.transitionTo("login");
    }

    const slide = this.slide;
    if (!slide) {
      return;
    }

    const result = await toggleFollow({ id: slide.id }, this.following);
    if (result) {
      this.following = result.following;
    }
  }

  // 分享走 Discourse 原生那套（系统分享面板优先，否则复制话题 share 地址）
  @action
  async share(event) {
    event?.stopPropagation();
    const path = this.topicPath;
    const url = path ? window.location.origin + path : window.location.href;
    const title = this.slide?.title || document.title;

    try {
      await nativeShare(this.capabilities, { url, title });
      return;
    } catch {
      // 没有系统分享面板：退回复制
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

  // 退出沉浸页：回到「当前正在看的那一支」的帖子内页，而不是列表。
  @action
  goBack(event) {
    event?.stopPropagation?.();
    this.leaveToTopic();
  }

  // 退出沉浸页：用 replaceWith 而不是 transitionTo。
  //
  // 目标地址是「当前这一屏」对应的帖子内页（滑到第几个视频就回第几个）。
  // 用 replace 是因为沉浸页那条历史本来就该被这条内页顶掉：
  // 顶掉之后，从内页再按返回才会落到分类列表，而不是又弹回沉浸页。
  //
  // 目标按屏幕位置现算，不读 currentIndex：换屏要等滚动停稳（120ms 防抖）
  // 才更新它，手指刚离屏就按返回时它还是上一次的值，退回去就成了进来时那一帖。
  leaveToTopic() {
    const slide = this.#slideOnScreen() || this.slide;
    const path = slide ? "/t/" + slide.slug + "/" + slide.id : "discovery";

    // 按返回时 Ember 自己也在处理同一个 popstate（跳回进来那一页），
    // 两条跳转抢同一条历史。我们这条被它挤掉时整页跳过去，保证落到对应内页。
    this.router.replaceWith(path).catch(() => window.location.replace(path));
    this.#forgetExitTarget();
  }

  // 一集播完，自动接同一合集里的下一集。
  //
  // 只在同一合集内部往后走：
  //   · 最后一集停住，不绕回第一集，也不跳到下一个帖子
  //   · B 站读不到「播完」（跨域 iframe），那边天然不会触发
  //   · 从外面刚进来时不会自己去播，只有播完才接力
  @action
  async playNextInCollection() {
    const next = this.slideVideoIndex + 1;
    if (next >= this.videos.length) {
      return;
    }
    if (this.currentVideo?.kind === "bilibili") {
      return;
    }
    await this.switchVideo(next);
    this.#playWhenReady();
  }

  @action
  resumePlayback(event) {
    event?.preventDefault?.();
    event?.stopPropagation?.();
    this.playBlocked = false;
    this.player?.play();
  }

  @action
  togglePlay(event) {
    // 站内 <video> 自带原生控制条：点画面本来就是浏览器自己切播放/暂停。
    // 这里再切一次就变成「切两次 = 等于没切」，表现就是「点中间没反应」。
    // 所以只有点到不是 video 本体（黑边、iframe 屏）时才由我们接管。
    const onVideo = event?.target?.tagName === "VIDEO";
    if (onVideo) {
      return;
    }
    event?.stopPropagation();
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
  openSheet() {
    // 没登录就点这颗：直接去登录页（想发弹幕的前提是登录）
    if (!this.currentUser) {
      this.router.transitionTo("login");
      return;
    }
    // 打开面板不打断播放：只有点进输入框才暂停（见 focusDanmakuInput）。
    this.sheetOpen = true;
  }

  @action
  focusDanmakuInput() {
    this.inputFocused = true;
    if (this.player?.playing) {
      this.player.pause();
      this.#pausedByInput = true;
    }
  }

  @action
  blurDanmakuInput() {
    this.inputFocused = false;
    this.resumeAfterInput();
  }

  // 只恢复「我们暂停的那一次」：用户自己按了暂停的，收起面板不能替他播放。
  resumeAfterInput() {
    if (!this.#pausedByInput) {
      return;
    }
    this.#pausedByInput = false;
    this.player?.play();
  }

  @action
  openDetail(event) {
    event?.stopPropagation?.();
    this.detailOpen = true;
    // 不暂停播放。同一个页面里弹幕面板与评论面板都不暂停，
    // 只有这里暂停过 —— 而详情面板只占 62vh，画面还露着上半屏，
    // 用户是「边看边选下一支」，暂停只会打断他。
  }

  @action
  closeDetail() {
    this.detailOpen = false;
  }

  // 详情里点另一支：直接切到那一屏
  @action
  goSlide(index, event) {
    event?.stopPropagation?.();
    this.detailOpen = false;
    if (!this.track) {
      return;
    }
    this.track.scrollTop = index * (this.track.clientHeight || 1);
  }

  @action
  openCollection(event) {
    event?.stopPropagation();
    this.collectionOpen = true;
  }

  @action
  closeCollection() {
    this.collectionOpen = false;
  }

  @action
  registerListControls(controls) {
    this.listControls = controls;
  }

  @action
  locateCurrent() {
    this.listControls?.locate?.();
  }

  @action
  closeSheet() {
    this.sheetOpen = false;
    this.inputFocused = false;
    this.resumeAfterInput();
  }

  @action
  updateDraft(event) {
    this.draft = event.target.value;
  }

  @action
  pickStyle(value) {
    this.style = value;
  }

  swatchStyle(value) {
    return trustHTML(`background-color: ${value};`);
  }

  @action
  pickColor(value) {
    this.color = value;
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
  pickArea(value) {
    this.area = value;
    this.#applyDanmakuPrefs();
    this.#saveDanmakuPrefs();
  }

  @action
  pickFont(value) {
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

  // 这一屏当前播到第几毫秒。读不到就是 0（B 站这类没有接口的源）。
  playingSeconds() {
    const player = this.player;
    if (!player?.ready) {
      return 0;
    }
    return Math.round(player.currentTime * 1000);
  }

  // 点列表里的时间：把播放进度跳到那条弹幕的时间点（与视频内页同一套）。
  @action
  seekTo(ms) {
    const seconds = Math.max(0, (Number(ms) || 0) / 1000);
    try {
      this.player?.seek(seconds);
    } catch {
      // 元数据还没到时赋值会抛，忽略
    }
  }

  @action
  toggleDanmaku(event) {
    event?.stopPropagation();
    this.danmakuOn = !this.danmakuOn;
    this.layer?.setOptions({ visible: this.danmakuOn });
  }

  @action
  async send(event) {
    event.preventDefault();

    const slide = this.slide;
    if (!this.canSubmit || !slide) {
      return;
    }

    const body = this.draft.trim();
    const atMs = this.playingSeconds();
    const style = this.style;
    const color = this.color;

    this.sending = true;
    this.draft = "";

    try {
      // 一条线在 session.send 里：乐观上屏 → 回执换 id → 只进列表，不重复上屏。
      const row = await this.session?.send(
        { body, atMs, style, color },
        { layer: this.layer }
      );
      if (row) {
        // 发完就收面板：面板占了下半屏，不收掉就看不到刚发出去的那条弹幕。
        this.closeSheet();
      }
    } finally {
      this.sending = false;
    }
  }

  @action
  listCurrentMs() {
    return this.playingSeconds();
  }

  #applyDanmakuPrefs() {
    this.layer?.setOptions({
      visible: this.danmakuOn,
      opacity: this.opacity / 100,
      speed: this.speed / 100,
      area: this.area,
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

  #restoreIndex(element, index, attempt = 0) {
    if (!element) {
      this.#restoreTimer = null;
      return;
    }
    window.clearTimeout(this.#restoreTimer);
    const height = element.clientHeight || 0;
    const target = index * height;
    const done = height > 0 && Math.abs(element.scrollTop - target) <= 2;
    if (done || attempt > 15) {
      this.#restoreTimer = null;
      return;
    }
    if (height > 0) {
      element.scrollTop = target;
    }
    this.#restoreTimer = window.setTimeout(
      () => this.#restoreIndex(element, index, attempt + 1),
      100
    );
  }

  // 屏幕上正在显示的那一屏：按每屏自己的位置比，不用「轨道高度 × 序号」。
  // 手机地址栏伸缩时轨道高和单屏高不一定相等，乘出来会偏好几屏。
  // 整页加载进来的沉浸页收不到 popstate（返回是换文档），所以把「屏幕上是哪一帖」
  // 和「进来时是哪一帖」留在会话里：落回那一帖后由帖子页把它换回来。
  #rememberExitTarget(slide) {
    try {
      sessionStorage.setItem(
        "video-room:exit-target",
        JSON.stringify({
          path: "/t/" + slide.slug + "/" + slide.id,
          id: slide.id,
          fromId: this.args.model?.initialTopic || null,
          at: Date.now(),
        })
      );
    } catch {
      // 隐私模式下 sessionStorage 可能不可用，不影响正常返回
    }
  }

  #forgetExitTarget() {
    try {
      sessionStorage.removeItem("video-room:exit-target");
    } catch {
      // 同上
    }
  }

  #slideOnScreen() {
    const track = this.track;
    if (!track || !track.children.length) {
      return null;
    }

    const top = track.scrollTop;
    let nearest = null;
    let nearestGap = Infinity;

    [...track.children].forEach((element, position) => {
      const gap = Math.abs(element.offsetTop - top);
      if (gap < nearestGap) {
        nearestGap = gap;
        nearest = Number(element.dataset.index ?? position);
      }
    });

    return this.slides[nearest] || null;
  }

  // 真正切到某一屏：只在滚动停稳之后调，避免翻页途中把正在播的视频换掉。
  #applyIndex(index, scroller) {
    if (index === this.currentIndex) {
      this.maybeLoadMore();
      return;
    }
    this.currentIndex = index;
    this.syncUrl();
    this.loadSlide();
    const slide = scroller?.children[index];
    if (slide) {
      window.clearTimeout(this.#enterTimer);
      slide.classList.add("is-entering");
      this.#enterTimer = window.setTimeout(
        () => slide.classList.remove("is-entering"),
        280
      );
    }
    this.maybeLoadMore();
  }

  // 一直等到 scrollTop 落在一整屏上（连续两拍不动）才认当前屏。
  // 浏览器吸附动画有时比 160ms 长，等一次就放弃会让画面停在旧的一屏上。
  #settleIndex(prevTop = null, stable = 0, elapsed = 0) {
    const scroller = this.track;
    if (!scroller) {
      return;
    }
    const h = scroller.clientHeight || 1;
    const top = scroller.scrollTop;
    const index = Math.round(top / h);
    const aligned = Math.abs(top - index * h) <= 2;
    const stopped = prevTop !== null && Math.abs(top - prevTop) < 1;

    if ((aligned && stopped) || elapsed > 1200) {
      this.#applyIndex(index, scroller);
      return;
    }

    window.clearTimeout(this.#swapTimer);
    this.#swapTimer = window.setTimeout(
      () => this.#settleIndex(top, stopped ? stable + 1 : 0, elapsed + 80),
      80
    );
  }

  // 头像、点赞、标题只依赖 /t/<id>.json；弹幕到了再上屏，不拖着互动栏一起等。
  #loadDanmakuInBackground() {
    this.loadDanmaku().catch(() => {
      // 弹幕取失败不影响看视频；列表打开时会显示重试
    });
  }

  #ensureSession(topicId, videoIndex) {
    if (
      this.session &&
      this.session.topicId === topicId &&
      this.session.videoIndex === videoIndex
    ) {
      return;
    }

    this.session?.destroy();
    this.session = new DanmakuSession({ topicId, videoIndex });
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
    this.session.onSync = () => this.#loadDanmakuInBackground();
    this.session.subscribe(this.messageBus);
  }

  /**
   * 这一支视频的画面比例。
   *
   * 弹幕层、全屏命中区都按这个比例铺，所以竖屏视频（YouTube Shorts 那种
   * 9:16）必须按 9:16 铺，不能沿用上一支横屏留下的 16:9。
   *
   * 站内 <video> 能读到 videoWidth/videoHeight；跨域 iframe 读不到，
   * 只能按来源判：YouTube 竖屏地址（/shorts/）就是 9:16，其余按 16:9。
   * 换屏时先回到默认值，再由 registerVideo / registerYoutubeHost 覆盖。
   */
  #syncAspect() {
    this.#aspectToken++;
    const video = this.currentVideo;
    if (!video) {
      this.aspect = DEFAULT_ASPECT;
      return;
    }
    if (video.kind === "youtube" && video.vertical) {
      this.aspect = "9 / 16";
      return;
    }
    // 站内视频等 loadedmetadata 报真实尺寸；这里先给一个不误导的默认值
    this.aspect = DEFAULT_ASPECT;
  }

  /**
   * 跨域 iframe 读不到画面尺寸，按 oar2 原始比例缩略图反推真实比例。
   * 取不到就保留先前的值（竖屏链接给的 9 / 16 或默认 16 / 9）。
   */
  async #refineYoutubeAspect() {
    const video = this.currentVideo;
    const token = this.#aspectToken;
    const resolved = await resolveYoutubeAspect(video?.videoId);
    if (
      !resolved ||
      token !== this.#aspectToken ||
      this.currentVideo !== video
    ) {
      return;
    }
    this.aspect = resolved;
    // 弹幕画布按元素尺寸绘制：比例一变立即重排，不等下一次 tick
    this.layer?.setOptions({});
  }

  /**
   * 换集之后重新挂播放器。
   *
   * #mountPlayer 只在 didInsert 时被调用，而换集不会让节点重新插入，
   * 所以换完必须自己再挂一次；否则摘掉旧的后就再也没人装新的，
   * 画面直接变黑（实测换到第 5 集 iframe 与 video 都是 0 个）。
   */
  #remountPlayer() {
    if (this.destroyed) {
      return;
    }
    this.#syncAspect();
    const video = this.currentVideo;

    if (!video) {
      this.#teardownPlayer();
      return;
    }

    // registerVideo/registerYoutubeHost 可能在 afterRender 之前已经挂好同一个源；
    // 这时再 remount 会把刚起来的 HLS 请求掐掉，画面黑屏。
    if (
      video.kind === "file" &&
      this.player?.kind === "file" &&
      this.player.video === this.videoElement &&
      this.player.src === (video.src || "")
    ) {
      return;
    }

    if (video.kind === "youtube") {
      if (this.youtubeHostElement) {
        this.#mountPlayer(() =>
          this.#playerFor(video, { youtubeHost: this.youtubeHostElement })
        );
        this.#refineYoutubeAspect();
      } else {
        this.#teardownPlayer();
      }
      return;
    }

    // B 站等跨域源走 iframe
    if (video.embed) {
      if (this.frame) {
        this.#mountPlayer(() => this.#playerFor(video, { iframe: this.frame }));
      } else {
        this.#teardownPlayer();
      }
      return;
    }

    // 站内文件
    if (this.videoElement) {
      this.#mountPlayer(() =>
        this.#playerFor(video, { videoElement: this.videoElement })
      );
    } else {
      this.#teardownPlayer();
    }
  }

  // 建播放器只从这里走：把「一集播完接下一集」统一挂上。
  //
  // 之前换集会走 #remountPlayer，那条分支自己 new 播放器、
  // 没有这个回调，于是自动续播只在首屏有效、一换集就失灵。
  #playerFor(video, elements) {
    return createPlayer(video, {
      ...elements,
      onEnded: () => this.playNextInCollection(),
      onPlayBlocked: () => {
        this.playBlocked = true;
      },
    });
  }

  /** 换播放器只在这一处：先拆旧的再装新的，组件不再判断是哪种源。 */
  #mountPlayer(build) {
    this.#teardownPlayer();
    const player = build();
    if (!player) {
      return;
    }
    this.player = player;
    this.startTicking();
  }

  #teardownPlayer() {
    window.clearTimeout(this.#playTimer);
    this.#playTimer = null;
    this.player?.destroy?.();
    this.player = null;
  }

  // YouTube 的播放器要等 IFrame API 建好才收命令，站内视频要等 metadata，
  // 所以这里等它就绪再播，而不是挂上就立刻 play。
  #playWhenReady(attempt = 0) {
    const player = this.player;
    if (!player) {
      return;
    }
    if (player.ready) {
      player.play?.();
      return;
    }
    if (attempt > 30) {
      return;
    }
    this.#playTimer = setTimeout(() => this.#playWhenReady(attempt + 1), 100);
  }

  // /t/<id>.json → { detail, firstPost, videos }
  #payloadOf(data) {
    const firstPost = data.post_stream?.posts?.[0] || null;
    // 服务端按集整理好的那份带标题与封面（B 站 iframe 自己不带这两样）。
    // 有就用它 —— 前端不再自己从正文解析一遍，两套判据容易对不上。
    const fromServer = mapEpisodes(
      data.video_room_episodes,
      this.siteSettings.video_room_allowed_video_hosts
    );
    const videos = fromServer.length
      ? fromServer
      : videoSources(
          firstPost?.cooked || "",
          this.siteSettings.video_room_allowed_video_hosts
        );
    return { detail: data, firstPost, videos };
  }

  #applySlideData({ detail, firstPost, videos }) {
    this.detail = detail;
    this.firstPost = firstPost;
    this.videos = videos;
    // 这一份也给评论面板：它可能是预取进来的，PreloadStore 里已经被别人取走。
    primeTopicCache(this.slide?.id, detail);
    this.readPostState();
    this.slideReady = true;
    this.noVideo = !this.videos.length;
    // 视频节点的 src 是这次 tracked 状态改完后才渲染的，必须等 afterRender
    // 再挂播放器，否则会拿空 src 建 FilePlayer，HLS 永远 attach 不上。
    scheduleOnce("afterRender", this, this.#remountPlayer);
  }

  <template>
    <div
      class="vr-immersive {{if this.sheetOpen 'is-dm-open'}}"
      {{willDestroy this.teardown}}
      {{this.escToClose}}
    >
      <div
        class="vr-immersive__track"
        {{didInsert this.captureTrack}}
        {{on "scroll" this.onScroll}}
      >
        {{#each this.slides as |slide index|}}
          <section class="vr-immersive__slide" data-index={{index}}>
            {{! 不是当前屏的那些都先铺一张封面：手指拖到一半时不能是纯黑一块 }}
            {{#if (and (not (eq index this.currentIndex)) slide.cover)}}
              <img
                alt=""
                class="vr-immersive__slide-cover"
                decoding="async"
                loading="lazy"
                src={{slide.cover}}
              />
            {{/if}}
            {{#if (eq index this.currentIndex)}}
              {{! 返回键放顶部左侧（LightSNS 就是左上角一颗），不混在右侧动作栏里 }}
              <div
                class="vr-immersive__topbar
                  {{if this.slideReady '' 'is-loading'}}"
              >
                <button
                  aria-label={{i18n "video_room.back"}}
                  class="vr-immersive__topbar-btn"
                  title={{i18n "video_room.back"}}
                  type="button"
                  {{on "click" this.goBack}}
                >
                  {{dIcon "arrow-left"}}
                </button>
              </div>

              <div
                class="vr-immersive__stage {{if this.fsOn 'is-fullscreen'}}"
                style={{this.aspectStyle}}
                {{didInsert this.registerStage}}
                {{this.stageGestures}}
                {{on "click" this.togglePlay}}
              >
                {{#if this.noVideo}}
                  <p class="vr-immersive__novideo">{{i18n
                      "video_room.no_video_here"
                    }}</p>
                {{/if}}

                {{#if this.currentVideo}}
                  {{#if this.currentVideo.src}}
                    <video
                      class="vr-immersive__player"
                      controls
                      key={{concat "ep-" slide.id "-" this.slideVideoIndex}}
                      playsinline
                      preload="metadata"
                      src={{this.currentVideo.src}}
                      {{didInsert this.registerVideo}}
                    ></video>
                  {{else if (eq this.currentVideo.kind "youtube")}}
                    {{! 官方 IFrame API 要自己建播放器节点，这里只给挂载点 }}
                    <div
                      class="vr-immersive__frame vr-immersive__frame--yt"
                      key={{concat "yt-" slide.id "-" this.slideVideoIndex}}
                      {{didInsert this.registerYoutubeHost}}
                    ></div>
                  {{else}}
                    <iframe
                      allow="autoplay; fullscreen *; picture-in-picture"
                      class="vr-immersive__frame"
                      frameborder="0"
                      key={{concat "fr-" slide.id "-" this.slideVideoIndex}}
                      sandbox="allow-same-origin allow-scripts allow-forms allow-presentation"
                      src={{this.currentVideo.embed}}
                      title={{i18n "video_room.video_frame_title"}}
                      {{didInsert this.registerFrame}}
                    ></iframe>
                  {{/if}}
                {{/if}}

                {{! 弹幕层只在有弹幕的屏上挂：B 站那屏没时间源，挂了也不会画。
                      这里必须用 #if 而不是在 registerLayer 里 return：换集时
                      （slideVideoIndex 从 0 变 1）这个 div 没有 key，不会重建，
                      didInsert 不再触发，旧层就一直留着。 #if 才会真的把它拿掉。 }}
                {{#if this.playBlocked}}
                  <button
                    class="vr-immersive__resume"
                    type="button"
                    {{on "click" this.resumePlayback}}
                  >{{i18n "video_room.tap_to_play"}}</button>
                {{/if}}

                {{#if this.danmakuAvailable}}
                  <div class="vr-immersive__screen"></div>

                  {{! 弹幕铺满整个屏幕，不跟着视频画面走：
                      横屏竖屏都覆盖整块画面，轨道与碰撞都按整屏算。 }}
                  <div
                    class="vr-immersive__danmaku"
                    {{didInsert this.registerLayer}}
                  ></div>
                {{/if}}

                {{! 跨域 iframe 会吞掉所有手指事件，外面收不到滚动，上下滑就换不了视频。
                       「没有站内 src」的屏（iframe / 空屏）都在这里盖两条命中区，上下各 4rem；
                       中间 16:9 那块与底部平台控制条全部留给播放器自己。 }}
                {{#unless this.currentVideo.src}}
                  <div
                    aria-hidden="true"
                    class="vr-immersive__swipe-band --top"
                  ></div>
                  <div
                    aria-hidden="true"
                    class="vr-immersive__swipe-band --bottom"
                  ></div>
                {{/unless}}

                {{! B 站的 iframe 铺满整个舞台，它自己的控制条（含全屏键）也在舞台底沿，
                      所以命中区贴在舞台右下角、压过底部信息与互动栏，才能盖住那个键。 }}
                {{#if this.showFullscreenButton}}
                  <button
                    aria-label={{i18n "video_room.fullscreen"}}
                    class="vr-immersive__fs"
                    title={{i18n "video_room.fullscreen"}}
                    type="button"
                    {{on "click" this.toggleFullscreen}}
                  ></button>
                {{/if}}

                {{#if this.selectedDanmaku}}
                  <VideoRoomDanmakuMenu
                    @onBlock={{this.blockDanmakuUser}}
                    @onClose={{this.closeDanmakuMenu}}
                    @onDelete={{this.deleteDanmaku}}
                    @onReport={{this.reportDanmaku}}
                    @reasons={{this.flagReasons}}
                    @row={{this.selectedDanmaku}}
                    @style={{this.danmakuMenuStyle}}
                  />
                {{/if}}
              </div>

              <VideoRoomActionRail
                @author={{this.author}}
                @bookmarked={{this.bookmarked}}
                @canLike={{this.canLike}}
                @commentCount={{this.commentCount}}
                @creator={{this.creator}}
                @danmakuAvailable={{this.danmakuAvailable}}
                @danmakuCount={{this.danmakuCount}}
                @following={{this.following}}
                @likeCount={{this.likeCountView}}
                @liked={{this.liked}}
                @onBookmark={{this.toggleBookmark}}
                @onComments={{this.openComments}}
                @onDanmaku={{this.openSheet}}
                @onFollow={{this.toggleFollow}}
                @onLike={{this.toggleLike}}
                @onShare={{this.share}}
                @ready={{this.slideReady}}
                @sheetOpen={{this.sheetOpen}}
              />

              <div
                class="vr-immersive__bottom
                  {{if this.slideReady '' 'is-loading'}}"
              >
                {{#if this.author}}
                  <a
                    class="vr-immersive__author"
                    href={{concat "/u/" this.author}}
                  >@{{this.author}}</a>
                {{/if}}

                <button
                  class="vr-immersive__title {{if this.expanded 'is-expanded'}}"
                  type="button"
                  {{on "click" this.openDetail}}
                >{{slide.title}}</button>

                {{#if this.excerptText}}
                  <p class="vr-immersive__desc">{{this.excerptText}}</p>
                {{/if}}

                <div class="vr-immersive__meta">{{this.metaLine}}</div>

                {{#if this.hasCollection}}
                  <button
                    class="vr-immersive__collection"
                    type="button"
                    {{on "click" this.openCollection}}
                  >
                    {{dIcon "list"}}
                    <span class="vr-immersive__collection-title">{{i18n
                        "video_room.collection"
                      }}
                      ·
                      {{slide.title}}</span>
                    <span
                      class="vr-immersive__collection-ep"
                    >{{this.collectionMeta}}</span>
                    {{dIcon "chevron-right"}}
                  </button>
                {{/if}}
              </div>
            {{/if}}
          </section>
        {{/each}}
      </div>

      {{! 弹幕面板：上半是发弹幕（形态 / 颜色 / 输入），下半是弹幕列表，
          整块占屏幕高度 55%，上面 45% 仍能看到画面。 }}
      {{#if this.sheetOpen}}
        <VideoRoomDanmakuPanel
          @area={{this.area}}
          @baseUrl={{this.danmakuListBaseUrl}}
          @canColor={{this.canColor}}
          @canSend={{this.canSend}}
          @canSubmit={{this.canSubmit}}
          @color={{this.color}}
          @count={{this.danmakuCount}}
          @danmakuOn={{this.danmakuOn}}
          @draft={{this.draft}}
          @font={{this.font}}
          @getCurrentMs={{this.listCurrentMs}}
          @inputFocused={{this.inputFocused}}
          @keyword={{this.keyword}}
          @maxLength={{this.maxLength}}
          @onBlur={{this.blurDanmakuInput}}
          @onChanged={{this.reloadDanmaku}}
          @onClose={{this.closeSheet}}
          @onFocus={{this.focusDanmakuInput}}
          @onInput={{this.updateDraft}}
          @onKeywordInput={{this.updateKeyword}}
          @onPickArea={{this.pickArea}}
          @onPickColor={{this.pickColor}}
          @onPickFont={{this.pickFont}}
          @onPickStyle={{this.pickStyle}}
          @onSeek={{this.seekTo}}
          @onSetOpacity={{this.setOpacity}}
          @onSetSpeed={{this.setSpeed}}
          @onSubmit={{this.send}}
          @onToggleDanmaku={{this.toggleDanmaku}}
          @onToggleType={{this.toggleType}}
          @opacity={{this.opacity}}
          @palette={{this.palette}}
          @registerControls={{this.registerListControls}}
          @session={{this.session}}
          @showBottom={{this.showBottom}}
          @showColor={{this.showColor}}
          @showScroll={{this.showScroll}}
          @showTop={{this.showTop}}
          @speed={{this.speed}}
          @style={{this.style}}
          @styleOptions={{this.styleOptions}}
        />
      {{/if}}
      {{#if this.detailOpen}}
        <VideoRoomDetailSheet
          @body={{this.slide.body}}
          @items={{this.otherSlides}}
          @meta={{this.metaLine}}
          @onClose={{this.closeDetail}}
          @onSelect={{this.goSlide}}
          @title={{this.slide.title}}
        />
      {{/if}}

      {{#if this.collectionOpen}}
        <VideoRoomCollectionSheet
          @items={{this.episodeItems}}
          @onClose={{this.closeCollection}}
          @onSelect={{this.switchVideo}}
        />
      {{/if}}
    </div>
  </template>
}
