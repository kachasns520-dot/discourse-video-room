/* eslint-disable ember/template-no-invalid-interactive -- 整屏手势 / 点击关闭遮罩：这些元素不是按钮，role=button 会让读屏把整块画面读成按钮，比禁用本条规则更糟。*/
import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { concat, fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import willDestroy from "@ember/render-modifiers/modifiers/will-destroy";
import { service } from "@ember/service";
import { modifier } from "ember-modifier";
import Category from "discourse/models/category";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import DanmakuLayer from "../lib/danmaku-layer.js";
import DanmakuSession from "../lib/danmaku-session.js";
import { reportVideoDuration } from "../lib/video-meta.js";
import { createPlayer } from "../lib/video-player.js";
import videoSources from "../lib/video-sources.js";
import {
  aspectFromSize,
  DEFAULT_ASPECT,
  ratioOf,
  resolveYoutubeAspect,
} from "../lib/youtube-aspect.js";
import VideoRoomDanmakuList from "./video-room-danmaku-list.gjs";
import VideoRoomDanmakuImportModal from "./modal/video-room-danmaku-import.gjs";

const TICK_MS = 100;

/**
 * 视频内页顶部的播放器（视频分类的话题页）。
 *
 * 版式照旧版视频页：
 *   播放器（画面里压着弹幕层）+ 弹幕输入条 + 分集；
 *   宽屏是播放器下面那排分集胶囊，窄屏收成一条「合集 N 个 / 第几集」，
 *   点开从底部升起抽屉。
 *
 * 弹幕条上的齿轮管「弹幕设置」：透明度、速度、显示区域（轨道占画面多少）。
 */
export default class VideoRoomTopicPlayer extends Component {
  @service siteSettings;
  @service currentUser;
  @service router;
  @service messageBus;
  @service modal;

  @tracked index = 0;
  // 画面比例：站内视频读真实尺寸，YouTube 用原始比例缩略图反推
  @tracked aspect = DEFAULT_ASPECT;
  @tracked danmakuRows = [];
  @tracked draft = "";
  @tracked sending = false;
  @tracked canSend = false;
  @tracked canColor = false;
  @tracked palette = ["#ffffff"];
  @tracked color = "#ffffff";
  @tracked style = "scroll";
  @tracked danmakuOn = true;
  @tracked showPalette = false;
  @tracked showSettings = false;
  @tracked showList = false;
  @tracked opacity = 100;
  @tracked speed = 100;
  @tracked area = 1;
  @tracked sheetOpen = false;
  @tracked biliTheater = false;
  @tracked biliFsActive = false;
  @tracked dragY = 0;
  // 点一条弹幕：弹一个小菜单（举报 / 删除），跟整屏房间里那套一致
  @tracked selected = null;
  @tracked menuAt = { left: 0, top: 0 };
  @tracked submenu = null;
  // 必须 @tracked：弹幕列表用 @session 监听它，换集时会换新实例。
  // 不 tracked 的话列表收不到更新，会挂着上一集的 snapshot。
  @tracked session = null;
  player = null;

  layer = null;
  intervalId = null;
  lastMs = -1;
  // 输入框暂停由我们自己发起时置真；发完 / 失焦只恢复这一次
  pausedByInput = false;
  sheetGestures = modifier((element) => {
    this.#sheet = element;

    const onStart = (event) => {
      const list = element.querySelector(".kpv-coll__list");
      const inList = !!event.target?.closest?.(".kpv-coll__list");
      if (inList && list && list.scrollTop > 0) {
        this.#startY = null;
        this.#pulling = false;
        return;
      }
      this.#startY = event.touches?.[0]?.clientY ?? null;
      this.#pulling = false;
    };

    const onMove = (event) => {
      if (this.#startY == null) {
        return;
      }
      const y = event.touches?.[0]?.clientY ?? this.#startY;
      const dy = y - this.#startY;
      if (dy <= 0) {
        this.dragY = 0;
        this.#pulling = false;
        return;
      }
      this.#pulling = true;
      this.dragY = dy;
      if (event.cancelable) {
        event.preventDefault();
      }
    };

    const onEnd = () => {
      const shouldClose = this.#pulling && this.dragY > 80;
      this.#startY = null;
      this.#pulling = false;
      this.dragY = 0;
      if (shouldClose) {
        this.closeSheet();
      }
    };

    element.addEventListener("touchstart", onStart, { passive: true });
    element.addEventListener("touchmove", onMove, { passive: false });
    element.addEventListener("touchend", onEnd, { passive: true });
    element.addEventListener("touchcancel", onEnd, { passive: true });

    return () => {
      element.removeEventListener("touchstart", onStart);
      element.removeEventListener("touchmove", onMove);
      element.removeEventListener("touchend", onEnd);
      element.removeEventListener("touchcancel", onEnd);
      if (this.#sheet === element) {
        this.#sheet = null;
      }
    };
  });

  #aspectToken = 0;

  // 下拉关闭。Ember 的 {{on "touchmove"}} 挂的是 passive 监听，preventDefault 无效，
  // 真机上下拉会被浏览器当成页面滚动抢走，所以用 ember-modifier 注册原生监听。
  #startY = null;

  #pulling = false;

  #sheet = null;

  willDestroy() {
    super.willDestroy(...arguments);
    document.documentElement.classList.remove("kpv-sheet-open");
  }

  get topic() {
    return this.args.outletArgs?.model;
  }

  get topicId() {
    return this.topic?.id;
  }

  // B 站自带那颗全屏只把自家网页铺满，等于没反应；这里贴透明命中区接管它。
  get biliFullscreenOn() {
    return this.biliFsActive || this.biliTheater;
  }

  // 测试用：暂时不渲染透明区，让 B 站自带的键直接接收点击。
  get showBilibiliFullscreen() {
    return false;
  }

  // B 站外链读不到播放进度，弹幕既不能按进度出、也不能记时间点，
  // 所以整条弹幕功能（输入条 / 列表 / 设置）在 B 站视频上不显示。
  get danmakuAvailable() {
    return this.current?.kind !== "bilibili";
  }

  get inVideoCategory() {
    const configured = Number(this.siteSettings.video_room_category);
    return !!configured && Number(this.topic?.category_id) === configured;
  }

  get cooked() {
    return this.topic?.postStream?.posts?.[0]?.cooked || "";
  }

  get videos() {
    // 服务端按集整理好的那份带标题与封面（B 站 iframe 自己不带这两样）。
    // 有就用它，没有才退回正文解析：这样老帖子和新帖子都能显示。
    const fromServer = this.topic?.video_room_episodes;
    if (Array.isArray(fromServer) && fromServer.length > 0) {
      return fromServer.map((ep) => ({
        kind: ep.kind,
        videoId: ep.video_id,
        title: ep.title,
        cover: ep.cover,
        duration: ep.duration_seconds,
        embed: this.#embedFor(ep),
        src: null,
      }));
    }

    if (!this.cooked) {
      return [];
    }
    return videoSources(
      this.cooked,
      this.siteSettings.video_room_allowed_video_hosts
    );
  }

  get current() {
    return this.videos[this.index] || null;
  }

  get visible() {
    return this.inVideoCategory && this.videos.length > 0;
  }

  get hasCollection() {
    return this.videos.length > 1;
  }

  get topicTitle() {
    return (this.topic?.title || "").trim();
  }

  // 分集清单：编号 + 这一集自己的标题 + 平台
  get items() {
    const fallback = this.topicTitle || i18n("video_room.collection");
    return this.videos.map((video, i) => {
      const own = typeof video?.title === "string" ? video.title.trim() : "";
      const provider =
        video?.kind === "bilibili"
          ? "B站"
          : video?.kind === "youtube"
            ? "YouTube"
            : i18n("video_room.local_video");
      return {
        index: i,
        cover: video?.cover || null,
        name: own || `${fallback} · ${i + 1}`,
        sub: provider,
        active: i === this.index,
      };
    });
  }

  get currentNumber() {
    return this.index + 1;
  }

  get currentItem() {
    return this.items[this.index] || this.items[0] || null;
  }

  // 宽屏那一排胶囊
  get pills() {
    return this.items.map((item) => ({
      index: item.index,
      label: "P" + (item.index + 1),
      title: item.name,
      active: item.active,
    }));
  }

  get canSubmit() {
    return this.canSend && !this.sending && this.draft.trim().length > 0;
  }

  get maxLength() {
    return this.siteSettings.video_room_danmaku_max_length || 100;
  }

  get areaOptions() {
    return [
      { value: 0.25, label: i18n("video_room.area_quarter") },
      { value: 0.5, label: i18n("video_room.area_half") },
      { value: 0.75, label: i18n("video_room.area_three") },
      { value: 1, label: i18n("video_room.area_full") },
    ];
  }

  get aspectStyle() {
    return `--vr-aspect: ${this.aspect}; --vr-ratio: ${ratioOf(this.aspect)};`;
  }

  get currentSeconds() {
    return this.player?.currentTime || 0;
  }

  get styleOptions() {
    return [
      { value: "scroll", label: i18n("video_room.style_scroll") },
      { value: "top", label: i18n("video_room.style_top") },
      { value: "bottom", label: i18n("video_room.style_bottom") },
    ];
  }

  get listBaseUrl() {
    return "/video-room/danmaku/" + this.topicId + "/" + this.index;
  }

  get menuStyle() {
    return "left:" + this.menuAt.left + "px;top:" + this.menuAt.top + "px";
  }

  get selectedAt() {
    const ms = Number(this.selected?.at_ms) || 0;
    const total = Math.floor(ms / 1000);
    return Math.floor(total / 60) + ":" + String(total % 60).padStart(2, "0");
  }

  get flagReasons() {
    return [
      { value: "off_topic", label: i18n("video_room.flag_off_topic") },
      { value: "inappropriate", label: i18n("video_room.flag_inappropriate") },
      { value: "spam", label: i18n("video_room.flag_spam") },
    ];
  }

  // 抽屉的初始位置用内联样式写死：插件 CSS 到位前抽屉会先按原位渲染一遍，
  // 手机上一进页面就闪一下合集列表。
  get sheetStyle() {
    if (this.dragY > 0) {
      return `transform: translateY(${this.dragY}px); transition: none;`;
    }
    if (!this.sheetOpen) {
      return "transform: translateY(100%) !important;";
    }
    return null;
  }

  get dotStyle() {
    return `background-color: ${this.color};`;
  }

  get categoryListPath() {
    const id = Number(this.siteSettings.video_room_category);
    const category = Category.findById(id);
    return category
      ? `/c/${Category.slugFor(category)}/${category.id}`
      : `/c/${id}`;
  }

  // 从沉浸页整页返回时收不到 popstate（那是换文档），浏览器会落回「进来时那一帖」。
  // 沉浸页把「当时屏幕上是哪一帖」存在会话里，这里把它换回来。
  // 只认「正好落回进来那一帖」+ 一分钟内，正常点进别的帖子不受影响。
  restoreExitTarget() {
    let saved;
    try {
      saved = JSON.parse(
        sessionStorage.getItem("video-room:exit-target") || "null"
      );
      sessionStorage.removeItem("video-room:exit-target");
    } catch {
      return;
    }

    if (!saved?.path || !saved.fromId || Date.now() - saved.at > 60000) {
      return;
    }

    // 只比 id：中文 slug 在地址里是百分号编码的，直接比字符串永远对不上。
    const currentId = window.location.pathname.split("/").pop();
    if (String(saved.fromId) !== currentId || String(saved.id) === currentId) {
      return;
    }

    this.router.replaceWith(saved.path);
  }

  // 从视频内页按返回，一律回到视频分类的列表页。
  //
  // 为什么需要这条：沉浸页里滑到第 N 个视频再返回，落的是第 N 个视频的内页；
  // 那条内页在历史里可能夹在别的地方，直接让浏览器返回会弹回沉浸页或别的页面。
  // 这里先垫一条同地址历史把「返回」接住，再 replace 到分类列表，
  // 用户按一次就到列表，中间不会闪一下沉浸页。
  installBackGuard() {
    if (this.backHandler) {
      return;
    }
    this.backHandler = () => {
      this.removeBackGuard();
      this.router.replaceWith(this.categoryListPath);
    };
    window.addEventListener("popstate", this.backHandler);
    // 同上：只有前面没有站内历史时才垫一条，避免历史里多出重复条目。
    if (window.history.length <= 1) {
      window.history.pushState({ videoRoomTopic: true }, "", window.location.href);
    }
  }

  removeBackGuard() {
    if (!this.backHandler) {
      return;
    }
    window.removeEventListener("popstate", this.backHandler);
    this.backHandler = null;
  }

  @action
  async toggleBilibiliFullscreen(event) {
    event?.preventDefault?.();
    event?.stopPropagation?.();

    // 系统 / CSS 兜底任一种全屏都一次点掉
    if (this.biliTheater || this.biliFsActive || document.fullscreenElement) {
      this.biliTheater = false;
      this.biliFsActive = false;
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

    // 对「舞台盒子」调全屏（同源）：浏览器把它铺满整屏、没有地址栏；
    // 而且全屏后我们的命中区还在同一个位置，再点一下就能退出。
    const stage =
      this.element?.querySelector(".kpv__stage") ||
      document.querySelector(".kpv__stage");
    if (!stage) {
      return;
    }
    const request = stage.requestFullscreen || stage.webkitRequestFullscreen;
    if (request) {
      try {
        await request.call(stage);
        this.biliFsActive = !!document.fullscreenElement;
        return;
      } catch {
        // iOS 不授元素全屏：落到 CSS 铺满
      }
    }
    this.biliTheater = true;
  }

  @action
  syncBiliFullscreenState() {
    this.biliFsActive = !!document.fullscreenElement;
    if (!this.biliFsActive) {
      this.biliTheater = false;
    }
  }

  @action
  markPage(element) {
    this.element = element;
    document.body.classList.add("vr-topic-player");
    this.installBackGuard();
    this.restoreExitTarget();
    // 正文里「整段只有一条播放地址」的段落由服务端标记（VideoRoom::SourceLine）。
    // 这里不再事后扫描 DOM：标记跟着 cooked 一起落库，前端只需要一条 CSS 按 class 收掉。
    this.fsHandler ||= () => this.syncBiliFullscreenState();
    document.addEventListener("fullscreenchange", this.fsHandler);
    document.addEventListener("webkitfullscreenchange", this.fsHandler);
    this.session = new DanmakuSession({
      topicId: this.topicId,
      videoIndex: this.index,
    });
    this.session.onChange = (rows) => {
      this.danmakuRows = rows;
      this.canSend = this.session.canSend;
      this.canColor = this.session.canColor;
      this.palette = this.session.palette;
      this.layer?.setQueue(rows);
    };
    this.session.onAppend = (row) => this.layer?.shoot?.(row);
    this.session.subscribe(this.messageBus);
    this.loadDanmaku();
  }

  @action
  unmarkPage() {
    this.removeBackGuard();
    document.body.classList.remove("vr-topic-player");
    document.documentElement.classList.remove("kpv-sheet-open");
    this.session?.destroy();
    this.session = null;
    if (this.fsHandler) {
      document.removeEventListener("fullscreenchange", this.fsHandler);
      document.removeEventListener("webkitfullscreenchange", this.fsHandler);
      this.fsHandler = null;
    }
    this.teardown();
  }

  @action
  async reloadDanmaku() {
    await this.loadDanmaku();
  }

  @action
  async loadDanmaku() {
    await this.session?.load();
  }

  @action
  select(index, event) {
    event?.stopPropagation?.();
    if (index === this.index || !this.videos[index]) {
      return;
    }
    this.layer?.clear();
    this.lastMs = -1;
    this.#resetAspect();
    this.index = index;
    this.danmakuRows = [];
    this.session?.setVideoIndex(index);
    this.loadDanmaku();
    this.closeSheet();
    // 选完这一集：画面露出来不足三成才滚回顶部，露得多就别动页面
    const stage = document.querySelector(".kpv__stage");
    if (stage) {
      const rect = stage.getBoundingClientRect();
      const seen =
        Math.min(rect.bottom, window.innerHeight) - Math.max(rect.top, 0);
      const ratio = rect.height > 0 ? Math.max(0, seen) / rect.height : 0;
      if (ratio < 0.3) {
        stage.scrollIntoView({ behavior: "smooth", block: "start" });
      }
    }
  }

  @action
  registerVideo(element) {
    const apply = () => {
      const aspect = aspectFromSize(element.videoWidth, element.videoHeight);
      if (aspect) {
        this.aspect = aspect;
        this.layer?.setOptions({});
      }
      // 站内视频的真实时长只有这里能拿到：回传给服务端存下来。
      reportVideoDuration(this.topicId, element);
    };
    element.addEventListener("loadedmetadata", apply);
    apply();
    this.#mountPlayer(() =>
      createPlayer(this.current, { videoElement: element })
    );
  }

  @action
  registerFrame(element) {
    this.#mountPlayer(() => createPlayer(this.current, { iframe: element }));
  }

  @action
  registerYoutubeHost(element) {
    this.#mountPlayer(() =>
      createPlayer(this.current, { youtubeHost: element })
    );
    this.#refineYoutubeAspect();
  }

  @action
  registerLayer(element) {
    this.layer?.destroy();
    // 照 LightSNS：容器监听 + 坐标反查。跨域 iframe（YouTube / B 站）
    // 收不到父页鼠标事件，那边整套不挂，操作走弹幕列表。
    this.layer = new DanmakuLayer(element, {
      interactive: !(this.current && this.current.embed),
    });
    this.layer.onItemClick = this.openDanmakuMenu;
    this.layer.setOptions({
      visible: this.danmakuOn,
      opacity: this.opacity / 100,
      speed: this.speed / 100,
      area: this.area,
    });
    this.layer.setQueue(this.danmakuRows);
  }

  @action
  teardown() {
    this.stopTicking();
    this.layer?.destroy();
    this.layer = null;
    this.#teardownPlayer();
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
    // 没在播就不喂时间：否则页面一加载就是第 0 秒，0 秒那批会直接上屏。
    if (!player.playing) {
      this.lastMs = ms;
      return;
    }
    if (ms === this.lastMs) {
      return;
    }
    this.lastMs = ms;
    this.layer.tick(ms);
  }

  @action
  focusInput() {
    // 没登录就点输入框：直接去登录页（和「想发」这个动作一致）
    if (!this.currentUser) {
      this.router.transitionTo("login");
      return false;
    }
    this.pauseForInput();
    return true;
  }

  @action
  blurInput() {
    this.resumeAfterInput();
  }

  // 点输入框才算「要写弹幕」：此时暂停，写完或收起来再接着放。
  // 怎么暂停由适配层决定（站内源停元素，跨域源发命令）。
  pauseForInput() {
    this.pausedByInput = true;
    this.player?.pause();
  }

  resumeAfterInput() {
    if (!this.pausedByInput) {
      return;
    }
    this.pausedByInput = false;
    this.player?.play();
  }

  @action
  updateDraft(event) {
    this.draft = event.target.value;
  }

  @action
  toggleDanmaku() {
    this.danmakuOn = !this.danmakuOn;
    this.layer?.setOptions({ visible: this.danmakuOn });
  }

  @action
  pickStyle(value) {
    this.style = value;
  }

  @action
  togglePalette(event) {
    event?.stopPropagation?.();
    this.showPalette = !this.showPalette;
    this.showSettings = false;
  }

  @action
  toggleSettings(event) {
    event?.stopPropagation?.();
    this.showSettings = !this.showSettings;
    this.showPalette = false;
    this.showList = false;
  }

  @action
  toggleList(event) {
    event?.stopPropagation?.();
    this.showList = !this.showList;
    this.showPalette = false;
    this.showSettings = false;
  }

  // 点列表里的时间：把播放进度跳到那条弹幕的时间点。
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
  setOpacity(event) {
    this.opacity = Number(event.target.value);
    this.layer?.setOptions({ opacity: this.opacity / 100 });
  }

  @action
  setSpeed(event) {
    this.speed = Number(event.target.value);
    this.layer?.setOptions({ speed: this.speed / 100 });
  }

  @action
  setArea(value) {
    this.area = value;
    this.layer?.setOptions({ area: value });
  }

  swatchStyle(value) {
    return `background-color: ${value};`;
  }

  @action
  pickColor(value) {
    this.color = value;
    this.showPalette = false;
  }

  @action
  async send(event) {
    event?.preventDefault?.();
    if (!this.currentUser) {
      this.router.transitionTo("login");
      return;
    }
    if (!this.canSubmit || !this.topicId) {
      return;
    }
    const body = this.draft.trim();
    const atMs = Math.round(this.currentSeconds * 1000);
    this.sending = true;
    this.draft = "";
    try {
      const row = await this.session?.send(
        { body, atMs, style: this.style, color: this.color },
        { layer: this.layer }
      );
      if (row) {
        // 发完就收起列表：不然面板还盖在画面上，看不到刚发出去的那条弹幕
        this.showList = false;
      }
    } finally {
      this.sending = false;
      this.resumeAfterInput();
    }
  }

  // 弹幕上点一下：举报 / 删除
  @action
  openDanmakuMenu(row, event) {
    if (!row) {
      return;
    }
    const host = this.element || document.querySelector(".kpv");
    const hostRect = host?.getBoundingClientRect();
    const rect = event?.currentTarget?.getBoundingClientRect?.();
    const width = 220;
    const height = 150;
    const centerX =
      rect && hostRect ? rect.x - hostRect.x + rect.width / 2 : 120;
    const rawTop = rect && hostRect ? rect.y - hostRect.y + rect.height + 8 : 8;
    this.menuAt = {
      left: Math.min(
        Math.max(8, centerX - width / 2),
        Math.max(8, (hostRect?.width || 320) - width - 8)
      ),
      top: Math.min(
        Math.max(8, rawTop),
        Math.max(8, (hostRect?.height || 240) - height - 8)
      ),
    };
    this.submenu = null;
    this.selected = row;
    if (this.player?.playing) {
      this.player.pause();
    }
  }

  @action
  closeDanmakuMenu() {
    this.selected = null;
    this.submenu = null;
  }

  @action
  backDanmakuMenu() {
    this.submenu = null;
  }

  @action
  showReport() {
    this.submenu = "report";
  }

  @action
  showDelete() {
    this.submenu = "delete";
  }

  @action
  async reportDanmaku(event) {
    const row = this.selected;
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
    const row = this.selected;
    if (!row) {
      return;
    }
    const ok = await this.session?.remove(row);
    if (ok) {
      this.closeDanmakuMenu();
    }
  }

  // 合集抽屉（窄屏）
  @action
  toggleSheet() {
    this.sheetOpen = !this.sheetOpen;
    this.dragY = 0;
    document.documentElement.classList.toggle("kpv-sheet-open", this.sheetOpen);
  }

  @action
  closeSheet() {
    if (!this.sheetOpen) {
      return;
    }
    this.sheetOpen = false;
    this.dragY = 0;
    document.documentElement.classList.remove("kpv-sheet-open");
  }

  @action
  listCurrentMs() {
    return Math.round(this.currentSeconds * 1000);
  }

  /** 换集 / 换源时先回到 16:9，再由注册回调覆盖。 */
  #resetAspect() {
    this.#aspectToken++;
    this.aspect = DEFAULT_ASPECT;
  }

  async #refineYoutubeAspect() {
    const video = this.current;
    const token = this.#aspectToken;
    const resolved = await resolveYoutubeAspect(video?.videoId);
    if (!resolved || token !== this.#aspectToken || this.current !== video) {
      return;
    }
    this.aspect = resolved;
    this.layer?.setOptions({});
  }

  /**
   * 换播放器只在这一处：先拆掉旧的，再装新的。
   * 漂移的 100ms 计时器读的是适配层的统一接口，组件不再自己判断是哪种源。
   */
  // 每一集的播放地址：YouTube 走官方 embed（要 enablejsapi 才能读进度），
  // B 站走自己的 player.html。
  #embedFor(ep) {
    if (ep.kind === "youtube" && ep.video_id) {
      return `https://www.youtube-nocookie.com/embed/${ep.video_id}?rel=0&enablejsapi=1&origin=${encodeURIComponent(window.location.origin)}`;
    }
    if (ep.kind === "bilibili" && ep.video_id) {
      const param = ep.video_id.startsWith("av")
        ? `aid=${ep.video_id.slice(2)}`
        : `bvid=${ep.video_id}`;
      return `https://player.bilibili.com/player.html?${param}&high_quality=1&autoplay=0`;
    }
    return null;
  }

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
    this.player?.destroy?.();
    this.player = null;
  }

  // 管理员：把 B 站一集的弹幕导进当前这一集。
  @action
  openImport() {
    this.modal.show(VideoRoomDanmakuImportModal, {
      model: {
        topicId: this.topicId,
        videoIndex: this.index,
        episodes: this.items,
      },
    });
  }

  <template>
    {{#if this.visible}}
      <div
        class="kpv"
        data-video-index={{this.index}}
        {{didInsert this.markPage}}
        {{willDestroy this.unmarkPage}}
      >
        <div
          class="kpv__stage {{if this.biliFullscreenOn 'is-fullscreen'}}"
          style={{this.aspectStyle}}
        >
          {{#if this.current}}
            {{#if this.current.src}}
              <video
                class="kpv__video"
                controls
                key={{concat "topic-" this.index}}
                playsinline
                preload="metadata"
                src={{this.current.src}}
                {{didInsert this.registerVideo}}
              ></video>
            {{else if (eq this.current.kind "youtube")}}
              {{! 官方 IFrame API 需要自己建播放器节点，这里只给挂载点 }}
              <div
                class="kpv__frame kpv__frame--yt"
                key={{concat "topic-yt-" this.index}}
                {{didInsert this.registerYoutubeHost}}
              ></div>
            {{else}}
              <iframe
                allow="autoplay; fullscreen *; picture-in-picture"
                allowfullscreen
                class="kpv__frame"
                frameborder="0"
                key={{concat "topic-frame-" this.index}}
                src={{this.current.embed}}
                title={{i18n "video_room.video_frame_title"}}
                {{didInsert this.registerFrame}}
              ></iframe>
            {{/if}}
          {{/if}}

          <div class="kpv__danmaku" {{didInsert this.registerLayer}}></div>

          {{! B 站：它自带的那颗全屏只铺满自家网页，等于没用。
              这里贴一块透明命中区盖住它，点击时对 iframe 本身调全屏
              （浏览器铺满整屏、无地址栏，B 站自己切到全屏样式）。
              只在触屏上出：桌面用 B 站自带那颗就够。 }}
          {{#if this.showBilibiliFullscreen}}
            <button
              aria-label={{i18n "video_room.fullscreen"}}
              class="kpv__fs kpv__fs--bili"
              title={{i18n "video_room.fullscreen"}}
              type="button"
              {{on "click" this.toggleBilibiliFullscreen}}
            ></button>
          {{/if}}

          {{#if this.selected}}
            <div class="kpv__dm-menu" role="dialog" style={{this.menuStyle}}>
              <div class="kpv__dm-head">
                <span>{{this.selected.username}}</span>
                <span>{{this.selectedAt}}</span>
              </div>
              <p class="kpv__dm-text">{{this.selected.body}}</p>

              {{#if (eq this.submenu "report")}}
                <div class="kpv__dm-chips">
                  {{#each this.flagReasons as |reason|}}
                    <button
                      class="kpv__dm-chip"
                      data-value={{reason.value}}
                      type="button"
                      {{on "click" this.reportDanmaku}}
                    >
                      {{reason.label}}
                    </button>
                  {{/each}}
                </div>
              {{else if (eq this.submenu "delete")}}
                <div class="kpv__dm-chips">
                  <button
                    class="kpv__dm-chip is-danger"
                    type="button"
                    {{on "click" this.deleteDanmaku}}
                  >
                    {{i18n "video_room.delete_yes"}}
                  </button>
                  <button
                    class="kpv__dm-chip"
                    type="button"
                    {{on "click" this.backDanmakuMenu}}
                  >
                    {{i18n "video_room.cancel"}}
                  </button>
                </div>
              {{else}}
                <div class="kpv__dm-actions">
                  <button
                    class="kpv__dm-action"
                    type="button"
                    {{on "click" this.showReport}}
                  >
                    {{dIcon "flag"}}<span>{{i18n "video_room.report"}}</span>
                  </button>
                  {{#if this.selected.can_delete}}
                    <button
                      class="kpv__dm-action is-danger"
                      type="button"
                      {{on "click" this.showDelete}}
                    >
                      {{dIcon "trash-alt"}}<span>{{i18n
                          "video_room.remove"
                        }}</span>
                    </button>
                  {{/if}}
                  <button
                    class="kpv__dm-action"
                    type="button"
                    {{on "click" this.closeDanmakuMenu}}
                  >
                    {{dIcon "xmark"}}<span>{{i18n "video_room.cancel"}}</span>
                  </button>
                </div>
              {{/if}}
            </div>
          {{/if}}
        </div>

        {{#if this.danmakuAvailable}}
          <form class="kpv__bar" {{on "submit" this.send}}>
            <button
              class="kpv__dot"
              style={{this.dotStyle}}
              title={{i18n "video_room.danmaku_color"}}
              type="button"
              {{on "click" this.togglePalette}}
            ></button>
            <input
              class="kpv__input"
              maxlength={{this.maxLength}}
              placeholder={{i18n "video_room.danmaku_placeholder"}}
              type="text"
              value={{this.draft}}
              {{on "focus" this.focusInput}}
              {{on "blur" this.blurInput}}
              {{on "input" this.updateDraft}}
            />
            <button
              class="kpv__send"
              disabled={{not this.canSubmit}}
              type="submit"
            >
              {{i18n "video_room.send"}}
            </button>
            {{! 有弹幕时这颗键显示条数，没有才显示纯图标（跟沉浸页同一套） }}
            <button
              class="kpv__tool kpv__tool--dm {{if this.danmakuOn 'is-on'}}"
              title={{i18n "video_room.danmaku"}}
              type="button"
              {{on "click" this.toggleDanmaku}}
            >
              {{dIcon "comment-dots"}}
              {{#if this.danmakuRows.length}}
                <span class="kpv__tool-count">{{this.danmakuRows.length}}</span>
              {{/if}}
            </button>
            <button
              class="kpv__tool {{if this.showList 'is-on'}}"
              title={{i18n "video_room.danmaku_list"}}
              type="button"
              {{on "click" this.toggleList}}
            >
              {{dIcon "list"}}
            </button>
            <button
              class="kpv__tool {{if this.showSettings 'is-on'}}"
              title={{i18n "video_room.danmaku_settings"}}
              type="button"
              {{on "click" this.toggleSettings}}
            >
              {{dIcon "gear"}}
            </button>
          </form>

          {{! 点色点同时给出「弹幕形态」与「颜色」两组：形态在沉浸式那边一直是这个位置 }}
          {{#if this.showPalette}}
            <div class="kpv__palette">
              <div class="kpv__palette-row">
                <span class="kpv__palette-label">{{i18n
                    "video_room.danmaku_style"
                  }}</span>
                <div class="kpv__styles">
                  {{#each this.styleOptions as |item|}}
                    <button
                      class="kpv__style
                        {{if (eq item.value this.style) 'is-selected'}}"
                      type="button"
                      {{on "click" (fn this.pickStyle item.value)}}
                    >
                      {{item.label}}
                    </button>
                  {{/each}}
                </div>
              </div>

              <div class="kpv__palette-row">
                <span class="kpv__palette-label">{{i18n
                    "video_room.danmaku_color"
                  }}</span>
                <div class="kpv__swatches">
                  {{#each this.palette as |value|}}
                    <button
                      class="kpv__swatch
                        {{if (eq value this.color) 'is-selected'}}"
                      style={{this.swatchStyle value}}
                      type="button"
                      {{on "click" (fn this.pickColor value)}}
                    ></button>
                  {{/each}}
                </div>
              </div>
            </div>
          {{/if}}

          {{! 列表浮在弹幕条上方（照 LightSNS），不往下撑开页面 }}
          <div class="kpv__list-anchor">
            <VideoRoomDanmakuList
              @baseUrl={{this.listBaseUrl}}
              @getCurrentMs={{this.listCurrentMs}}
              @onChanged={{this.reloadDanmaku}}
              @onSeek={{this.seekTo}}
              @open={{this.showList}}
              @session={{this.session}}
            />
          </div>

          {{#if this.showSettings}}
            <div class="kpv__settings">
              <div class="kpv__setting-row">
                <span class="kpv__setting-name">{{i18n
                    "video_room.opacity"
                  }}</span>
                <span class="kpv__setting-value">{{this.opacity}}%</span>
              </div>
              <input
                class="kpv__slider"
                max="100"
                min="20"
                type="range"
                value={{this.opacity}}
                {{on "input" this.setOpacity}}
              />

              <div class="kpv__setting-row">
                <span class="kpv__setting-name">{{i18n
                    "video_room.speed"
                  }}</span>
                <span class="kpv__setting-value">{{this.speed}}%</span>
              </div>
              <input
                class="kpv__slider"
                max="200"
                min="50"
                type="range"
                value={{this.speed}}
                {{on "input" this.setSpeed}}
              />

              <div class="kpv__setting-row">
                <span class="kpv__setting-name">{{i18n
                    "video_room.area"
                  }}</span>
              </div>
              <div class="kpv__area-btns">
                {{#each this.areaOptions as |option|}}
                  <button
                    class="kpv__area-btn
                      {{if (eq option.value this.area) 'is-selected'}}"
                    type="button"
                    {{on "click" (fn this.setArea option.value)}}
                  >
                    {{option.label}}
                  </button>
                {{/each}}
              </div>
            </div>
          {{/if}}
        {{/if}}

        {{#if this.currentUser.staff}}
          <div class="kpv__import-row">
            <button
              class="kpv__import"
              type="button"
              {{on "click" this.openImport}}
            >
              {{i18n "video_room.import.open"}}
            </button>
          </div>
        {{/if}}

        {{#if this.hasCollection}}
          {{! 宽屏：播放器下面一排分集胶囊 }}
          <div class="kpv-pills">
            {{#each this.pills as |pill|}}
              <button
                class="kpv-pill {{if pill.active 'is-active'}}"
                title={{pill.title}}
                type="button"
                {{on "click" (fn this.select pill.index)}}
              >
                <span class="kpv-pill__n">{{pill.label}}</span>
                <span class="kpv-pill__t">{{pill.title}}</span>
              </button>
            {{/each}}
          </div>

          {{! 窄屏：一条合集条，点开从底部升起抽屉 }}
          <section class="kpv-coll {{if this.sheetOpen 'is-open'}}">
            <button
              class="kpv-coll__bar"
              type="button"
              {{on "click" this.toggleSheet}}
            >
              <span
                class="kpv-coll__bar-thumb
                  {{unless this.currentItem.cover 'is-empty'}}"
              >
                {{#if this.currentItem.cover}}
                  <img alt="" loading="lazy" src={{this.currentItem.cover}} />
                {{else}}
                  {{dIcon "play"}}
                {{/if}}
              </span>
              <span class="kpv-coll__bar-text">
                <span class="kpv-coll__bar-title">{{i18n
                    "video_room.collection"
                  }}
                  ·
                  {{this.videos.length}}</span>
                <span class="kpv-coll__bar-sub">{{this.currentNumber}}
                  ·
                  {{this.currentItem.name}}</span>
              </span>
              {{dIcon "chevron-up"}}
            </button>

            <div
              class="kpv-coll__backdrop"
              role="presentation"
              {{on "click" this.closeSheet}}
            ></div>

            <div
              class="kpv-coll__sheet"
              style={{this.sheetStyle}}
              {{this.sheetGestures}}
            >
              <div class="kpv-coll__handle"></div>
              <header class="kpv-coll__head">
                <span class="kpv-coll__title">{{i18n
                    "video_room.collection"
                  }}</span>
                <span class="kpv-coll__count">{{this.videos.length}}</span>
                <button
                  class="kpv-coll__close"
                  title={{i18n "video_room.collapse"}}
                  type="button"
                  {{on "click" this.closeSheet}}
                >
                  {{dIcon "xmark"}}
                </button>
              </header>
              <div class="kpv-coll__list">
                {{#each this.items key="index" as |item|}}
                  <button
                    class="kpv-coll__item {{if item.active 'is-current'}}"
                    type="button"
                    {{on "click" (fn this.select item.index)}}
                  >
                    <span
                      class="kpv-coll__thumb {{unless item.cover 'is-empty'}}"
                    >
                      {{#if item.cover}}
                        <img alt="" loading="lazy" src={{item.cover}} />
                      {{else}}
                        {{dIcon "play"}}
                      {{/if}}
                    </span>
                    <span class="kpv-coll__meta">
                      <span class="kpv-coll__name">{{item.name}}</span>
                      <span class="kpv-coll__sub">{{item.sub}}</span>
                    </span>
                  </button>
                {{/each}}
              </div>
            </div>
          </section>
        {{/if}}
      </div>
    {{/if}}
  </template>
}
/* eslint-disable ember/template-no-invalid-interactive -- 整屏手势 / 点击关闭遮罩：这些元素不是按钮，role=button 会让读屏把整块画面读成按钮，比禁用本条规则更糟。*/
import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { concat, fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import willDestroy from "@ember/render-modifiers/modifiers/will-destroy";
import { service } from "@ember/service";
import { modifier } from "ember-modifier";
import Category from "discourse/models/category";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import DanmakuLayer from "../lib/danmaku-layer.js";
import DanmakuSession from "../lib/danmaku-session.js";
import { reportVideoDuration } from "../lib/video-meta.js";
import { createPlayer } from "../lib/video-player.js";
import videoSources from "../lib/video-sources.js";
import {
  aspectFromSize,
  DEFAULT_ASPECT,
  ratioOf,
  resolveYoutubeAspect,
} from "../lib/youtube-aspect.js";
import VideoRoomDanmakuList from "./video-room-danmaku-list.gjs";

const TICK_MS = 100;

/**
 * 视频内页顶部的播放器（视频分类的话题页）。
 *
 * 版式照旧版视频页：
 *   播放器（画面里压着弹幕层）+ 弹幕输入条 + 分集；
 *   宽屏是播放器下面那排分集胶囊，窄屏收成一条「合集 N 个 / 第几集」，
 *   点开从底部升起抽屉。
 *
 * 弹幕条上的齿轮管「弹幕设置」：透明度、速度、显示区域（轨道占画面多少）。
 */
export default class VideoRoomTopicPlayer extends Component {
  @service siteSettings;
  @service currentUser;
  @service router;
  @service messageBus;

  @tracked index = 0;
  // 画面比例：站内视频读真实尺寸，YouTube 用原始比例缩略图反推
  @tracked aspect = DEFAULT_ASPECT;
  @tracked danmakuRows = [];
  @tracked draft = "";
  @tracked sending = false;
  @tracked canSend = false;
  @tracked canColor = false;
  @tracked palette = ["#ffffff"];
  @tracked color = "#ffffff";
  @tracked style = "scroll";
  @tracked danmakuOn = true;
  @tracked showPalette = false;
  @tracked showSettings = false;
  @tracked showList = false;
  @tracked opacity = 100;
  @tracked speed = 100;
  @tracked area = 1;
  @tracked sheetOpen = false;
  @tracked biliTheater = false;
  @tracked biliFsActive = false;
  @tracked dragY = 0;
  // 点一条弹幕：弹一个小菜单（举报 / 删除），跟整屏房间里那套一致
  @tracked selected = null;
  @tracked menuAt = { left: 0, top: 0 };
  @tracked submenu = null;
  // 必须 @tracked：弹幕列表用 @session 监听它，换集时会换新实例。
  // 不 tracked 的话列表收不到更新，会挂着上一集的 snapshot。
  @tracked session = null;
  player = null;

  layer = null;
  intervalId = null;
  lastMs = -1;
  // 输入框暂停由我们自己发起时置真；发完 / 失焦只恢复这一次
  pausedByInput = false;
  sheetGestures = modifier((element) => {
    this.#sheet = element;

    const onStart = (event) => {
      const list = element.querySelector(".kpv-coll__list");
      const inList = !!event.target?.closest?.(".kpv-coll__list");
      if (inList && list && list.scrollTop > 0) {
        this.#startY = null;
        this.#pulling = false;
        return;
      }
      this.#startY = event.touches?.[0]?.clientY ?? null;
      this.#pulling = false;
    };

    const onMove = (event) => {
      if (this.#startY == null) {
        return;
      }
      const y = event.touches?.[0]?.clientY ?? this.#startY;
      const dy = y - this.#startY;
      if (dy <= 0) {
        this.dragY = 0;
        this.#pulling = false;
        return;
      }
      this.#pulling = true;
      this.dragY = dy;
      if (event.cancelable) {
        event.preventDefault();
      }
    };

    const onEnd = () => {
      const shouldClose = this.#pulling && this.dragY > 80;
      this.#startY = null;
      this.#pulling = false;
      this.dragY = 0;
      if (shouldClose) {
        this.closeSheet();
      }
    };

    element.addEventListener("touchstart", onStart, { passive: true });
    element.addEventListener("touchmove", onMove, { passive: false });
    element.addEventListener("touchend", onEnd, { passive: true });
    element.addEventListener("touchcancel", onEnd, { passive: true });

    return () => {
      element.removeEventListener("touchstart", onStart);
      element.removeEventListener("touchmove", onMove);
      element.removeEventListener("touchend", onEnd);
      element.removeEventListener("touchcancel", onEnd);
      if (this.#sheet === element) {
        this.#sheet = null;
      }
    };
  });

  #aspectToken = 0;

  // 下拉关闭。Ember 的 {{on "touchmove"}} 挂的是 passive 监听，preventDefault 无效，
  // 真机上下拉会被浏览器当成页面滚动抢走，所以用 ember-modifier 注册原生监听。
  #startY = null;

  #pulling = false;

  #sheet = null;

  willDestroy() {
    super.willDestroy(...arguments);
    document.documentElement.classList.remove("kpv-sheet-open");
  }

  get topic() {
    return this.args.outletArgs?.model;
  }

  get topicId() {
    return this.topic?.id;
  }

  // B 站自带那颗全屏只把自家网页铺满，等于没反应；这里贴透明命中区接管它。
  get biliFullscreenOn() {
    return this.biliFsActive || this.biliTheater;
  }

  // 测试用：暂时不渲染透明区，让 B 站自带的键直接接收点击。
  get showBilibiliFullscreen() {
    return false;
  }

  // B 站外链读不到播放进度，弹幕既不能按进度出、也不能记时间点，
  // 所以整条弹幕功能（输入条 / 列表 / 设置）在 B 站视频上不显示。
  get danmakuAvailable() {
    return this.current?.kind !== "bilibili";
  }

  get inVideoCategory() {
    const configured = Number(this.siteSettings.video_room_category);
    return !!configured && Number(this.topic?.category_id) === configured;
  }

  get cooked() {
    return this.topic?.postStream?.posts?.[0]?.cooked || "";
  }

  get videos() {
    // 服务端按集整理好的那份带标题与封面（B 站 iframe 自己不带这两样）。
    // 有就用它，没有才退回正文解析：这样老帖子和新帖子都能显示。
    const fromServer = this.topic?.video_room_episodes;
    if (Array.isArray(fromServer) && fromServer.length > 0) {
      return fromServer.map((ep) => ({
        kind: ep.kind,
        videoId: ep.video_id,
        title: ep.title,
        cover: ep.cover,
        duration: ep.duration_seconds,
        embed: this.#embedFor(ep),
        src: null,
      }));
    }

    if (!this.cooked) {
      return [];
    }
    return videoSources(
      this.cooked,
      this.siteSettings.video_room_allowed_video_hosts
    );
  }

  get current() {
    return this.videos[this.index] || null;
  }

  get visible() {
    return this.inVideoCategory && this.videos.length > 0;
  }

  get hasCollection() {
    return this.videos.length > 1;
  }

  get topicTitle() {
    return (this.topic?.title || "").trim();
  }

  // 分集清单：编号 + 这一集自己的标题 + 平台
  get items() {
    const fallback = this.topicTitle || i18n("video_room.collection");
    return this.videos.map((video, i) => {
      const own = typeof video?.title === "string" ? video.title.trim() : "";
      const provider =
        video?.kind === "bilibili"
          ? "B站"
          : video?.kind === "youtube"
            ? "YouTube"
            : i18n("video_room.local_video");
      return {
        index: i,
        cover: video?.cover || null,
        name: own || `${fallback} · ${i + 1}`,
        sub: provider,
        active: i === this.index,
      };
    });
  }

  get currentNumber() {
    return this.index + 1;
  }

  get currentItem() {
    return this.items[this.index] || this.items[0] || null;
  }

  // 宽屏那一排胶囊
  get pills() {
    return this.items.map((item) => ({
      index: item.index,
      label: "P" + (item.index + 1),
      title: item.name,
      active: item.active,
    }));
  }

  get canSubmit() {
    return this.canSend && !this.sending && this.draft.trim().length > 0;
  }

  get maxLength() {
    return this.siteSettings.video_room_danmaku_max_length || 100;
  }

  get areaOptions() {
    return [
      { value: 0.25, label: i18n("video_room.area_quarter") },
      { value: 0.5, label: i18n("video_room.area_half") },
      { value: 0.75, label: i18n("video_room.area_three") },
      { value: 1, label: i18n("video_room.area_full") },
    ];
  }

  get aspectStyle() {
    return `--vr-aspect: ${this.aspect}; --vr-ratio: ${ratioOf(this.aspect)};`;
  }

  get currentSeconds() {
    return this.player?.currentTime || 0;
  }

  get styleOptions() {
    return [
      { value: "scroll", label: i18n("video_room.style_scroll") },
      { value: "top", label: i18n("video_room.style_top") },
      { value: "bottom", label: i18n("video_room.style_bottom") },
    ];
  }

  get listBaseUrl() {
    return "/video-room/danmaku/" + this.topicId + "/" + this.index;
  }

  get menuStyle() {
    return "left:" + this.menuAt.left + "px;top:" + this.menuAt.top + "px";
  }

  get selectedAt() {
    const ms = Number(this.selected?.at_ms) || 0;
    const total = Math.floor(ms / 1000);
    return Math.floor(total / 60) + ":" + String(total % 60).padStart(2, "0");
  }

  get flagReasons() {
    return [
      { value: "off_topic", label: i18n("video_room.flag_off_topic") },
      { value: "inappropriate", label: i18n("video_room.flag_inappropriate") },
      { value: "spam", label: i18n("video_room.flag_spam") },
    ];
  }

  // 抽屉的初始位置用内联样式写死：插件 CSS 到位前抽屉会先按原位渲染一遍，
  // 手机上一进页面就闪一下合集列表。
  get sheetStyle() {
    if (this.dragY > 0) {
      return `transform: translateY(${this.dragY}px); transition: none;`;
    }
    if (!this.sheetOpen) {
      return "transform: translateY(100%) !important;";
    }
    return null;
  }

  get dotStyle() {
    return `background-color: ${this.color};`;
  }

  get categoryListPath() {
    const id = Number(this.siteSettings.video_room_category);
    const category = Category.findById(id);
    return category
      ? `/c/${Category.slugFor(category)}/${category.id}`
      : `/c/${id}`;
  }

  // 从沉浸页整页返回时收不到 popstate（那是换文档），浏览器会落回「进来时那一帖」。
  // 沉浸页把「当时屏幕上是哪一帖」存在会话里，这里把它换回来。
  // 只认「正好落回进来那一帖」+ 一分钟内，正常点进别的帖子不受影响。
  restoreExitTarget() {
    let saved;
    try {
      saved = JSON.parse(
        sessionStorage.getItem("video-room:exit-target") || "null"
      );
      sessionStorage.removeItem("video-room:exit-target");
    } catch {
      return;
    }

    if (!saved?.path || !saved.fromId || Date.now() - saved.at > 60000) {
      return;
    }

    // 只比 id：中文 slug 在地址里是百分号编码的，直接比字符串永远对不上。
    const currentId = window.location.pathname.split("/").pop();
    if (String(saved.fromId) !== currentId || String(saved.id) === currentId) {
      return;
    }

    this.router.replaceWith(saved.path);
  }

  // 从视频内页按返回，一律回到视频分类的列表页。
  //
  // 为什么需要这条：沉浸页里滑到第 N 个视频再返回，落的是第 N 个视频的内页；
  // 那条内页在历史里可能夹在别的地方，直接让浏览器返回会弹回沉浸页或别的页面。
  // 这里先垫一条同地址历史把「返回」接住，再 replace 到分类列表，
  // 用户按一次就到列表，中间不会闪一下沉浸页。
  installBackGuard() {
    if (this.backHandler) {
      return;
    }
    this.backHandler = () => {
      this.removeBackGuard();
      this.router.replaceWith(this.categoryListPath);
    };
    window.addEventListener("popstate", this.backHandler);
    // 同上：只有前面没有站内历史时才垫一条，避免历史里多出重复条目。
    if (window.history.length <= 1) {
      window.history.pushState({ videoRoomTopic: true }, "", window.location.href);
    }
  }

  removeBackGuard() {
    if (!this.backHandler) {
      return;
    }
    window.removeEventListener("popstate", this.backHandler);
    this.backHandler = null;
  }

  @action
  async toggleBilibiliFullscreen(event) {
    event?.preventDefault?.();
    event?.stopPropagation?.();

    // 系统 / CSS 兜底任一种全屏都一次点掉
    if (this.biliTheater || this.biliFsActive || document.fullscreenElement) {
      this.biliTheater = false;
      this.biliFsActive = false;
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

    // 对「舞台盒子」调全屏（同源）：浏览器把它铺满整屏、没有地址栏；
    // 而且全屏后我们的命中区还在同一个位置，再点一下就能退出。
    const stage =
      this.element?.querySelector(".kpv__stage") ||
      document.querySelector(".kpv__stage");
    if (!stage) {
      return;
    }
    const request = stage.requestFullscreen || stage.webkitRequestFullscreen;
    if (request) {
      try {
        await request.call(stage);
        this.biliFsActive = !!document.fullscreenElement;
        return;
      } catch {
        // iOS 不授元素全屏：落到 CSS 铺满
      }
    }
    this.biliTheater = true;
  }

  @action
  syncBiliFullscreenState() {
    this.biliFsActive = !!document.fullscreenElement;
    if (!this.biliFsActive) {
      this.biliTheater = false;
    }
  }

  @action
  markPage(element) {
    this.element = element;
    document.body.classList.add("vr-topic-player");
    this.installBackGuard();
    this.restoreExitTarget();
    // 正文里「整段只有一条播放地址」的段落由服务端标记（VideoRoom::SourceLine）。
    // 这里不再事后扫描 DOM：标记跟着 cooked 一起落库，前端只需要一条 CSS 按 class 收掉。
    this.fsHandler ||= () => this.syncBiliFullscreenState();
    document.addEventListener("fullscreenchange", this.fsHandler);
    document.addEventListener("webkitfullscreenchange", this.fsHandler);
    this.session = new DanmakuSession({
      topicId: this.topicId,
      videoIndex: this.index,
    });
    this.session.onChange = (rows) => {
      this.danmakuRows = rows;
      this.canSend = this.session.canSend;
      this.canColor = this.session.canColor;
      this.palette = this.session.palette;
      this.layer?.setQueue(rows);
    };
    this.session.onAppend = (row) => this.layer?.shoot?.(row);
    this.session.subscribe(this.messageBus);
    this.loadDanmaku();
  }

  @action
  unmarkPage() {
    this.removeBackGuard();
    document.body.classList.remove("vr-topic-player");
    document.documentElement.classList.remove("kpv-sheet-open");
    this.session?.destroy();
    this.session = null;
    if (this.fsHandler) {
      document.removeEventListener("fullscreenchange", this.fsHandler);
      document.removeEventListener("webkitfullscreenchange", this.fsHandler);
      this.fsHandler = null;
    }
    this.teardown();
  }

  @action
  async reloadDanmaku() {
    await this.loadDanmaku();
  }

  @action
  async loadDanmaku() {
    await this.session?.load();
  }

  @action
  select(index, event) {
    event?.stopPropagation?.();
    if (index === this.index || !this.videos[index]) {
      return;
    }
    this.layer?.clear();
    this.lastMs = -1;
    this.#resetAspect();
    this.index = index;
    this.danmakuRows = [];
    this.session?.setVideoIndex(index);
    this.loadDanmaku();
    this.closeSheet();
    // 选完这一集：画面露出来不足三成才滚回顶部，露得多就别动页面
    const stage = document.querySelector(".kpv__stage");
    if (stage) {
      const rect = stage.getBoundingClientRect();
      const seen =
        Math.min(rect.bottom, window.innerHeight) - Math.max(rect.top, 0);
      const ratio = rect.height > 0 ? Math.max(0, seen) / rect.height : 0;
      if (ratio < 0.3) {
        stage.scrollIntoView({ behavior: "smooth", block: "start" });
      }
    }
  }

  @action
  registerVideo(element) {
    const apply = () => {
      const aspect = aspectFromSize(element.videoWidth, element.videoHeight);
      if (aspect) {
        this.aspect = aspect;
        this.layer?.setOptions({});
      }
      // 站内视频的真实时长只有这里能拿到：回传给服务端存下来。
      reportVideoDuration(this.topicId, element);
    };
    element.addEventListener("loadedmetadata", apply);
    apply();
    this.#mountPlayer(() =>
      createPlayer(this.current, { videoElement: element })
    );
  }

  @action
  registerFrame(element) {
    this.#mountPlayer(() => createPlayer(this.current, { iframe: element }));
  }

  @action
  registerYoutubeHost(element) {
    this.#mountPlayer(() =>
      createPlayer(this.current, { youtubeHost: element })
    );
    this.#refineYoutubeAspect();
  }

  @action
  registerLayer(element) {
    this.layer?.destroy();
    // 照 LightSNS：容器监听 + 坐标反查。跨域 iframe（YouTube / B 站）
    // 收不到父页鼠标事件，那边整套不挂，操作走弹幕列表。
    this.layer = new DanmakuLayer(element, {
      interactive: !(this.current && this.current.embed),
    });
    this.layer.onItemClick = this.openDanmakuMenu;
    this.layer.setOptions({
      visible: this.danmakuOn,
      opacity: this.opacity / 100,
      speed: this.speed / 100,
      area: this.area,
    });
    this.layer.setQueue(this.danmakuRows);
  }

  @action
  teardown() {
    this.stopTicking();
    this.layer?.destroy();
    this.layer = null;
    this.#teardownPlayer();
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
    // 没在播就不喂时间：否则页面一加载就是第 0 秒，0 秒那批会直接上屏。
    if (!player.playing) {
      this.lastMs = ms;
      return;
    }
    if (ms === this.lastMs) {
      return;
    }
    this.lastMs = ms;
    this.layer.tick(ms);
  }

  @action
  focusInput() {
    // 没登录就点输入框：直接去登录页（和「想发」这个动作一致）
    if (!this.currentUser) {
      this.router.transitionTo("login");
      return false;
    }
    this.pauseForInput();
    return true;
  }

  @action
  blurInput() {
    this.resumeAfterInput();
  }

  // 点输入框才算「要写弹幕」：此时暂停，写完或收起来再接着放。
  // 怎么暂停由适配层决定（站内源停元素，跨域源发命令）。
  pauseForInput() {
    this.pausedByInput = true;
    this.player?.pause();
  }

  resumeAfterInput() {
    if (!this.pausedByInput) {
      return;
    }
    this.pausedByInput = false;
    this.player?.play();
  }

  @action
  updateDraft(event) {
    this.draft = event.target.value;
  }

  @action
  toggleDanmaku() {
    this.danmakuOn = !this.danmakuOn;
    this.layer?.setOptions({ visible: this.danmakuOn });
  }

  @action
  pickStyle(value) {
    this.style = value;
  }

  @action
  togglePalette(event) {
    event?.stopPropagation?.();
    this.showPalette = !this.showPalette;
    this.showSettings = false;
  }

  @action
  toggleSettings(event) {
    event?.stopPropagation?.();
    this.showSettings = !this.showSettings;
    this.showPalette = false;
    this.showList = false;
  }

  @action
  toggleList(event) {
    event?.stopPropagation?.();
    this.showList = !this.showList;
    this.showPalette = false;
    this.showSettings = false;
  }

  // 点列表里的时间：把播放进度跳到那条弹幕的时间点。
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
  setOpacity(event) {
    this.opacity = Number(event.target.value);
    this.layer?.setOptions({ opacity: this.opacity / 100 });
  }

  @action
  setSpeed(event) {
    this.speed = Number(event.target.value);
    this.layer?.setOptions({ speed: this.speed / 100 });
  }

  @action
  setArea(value) {
    this.area = value;
    this.layer?.setOptions({ area: value });
  }

  swatchStyle(value) {
    return `background-color: ${value};`;
  }

  @action
  pickColor(value) {
    this.color = value;
    this.showPalette = false;
  }

  @action
  async send(event) {
    event?.preventDefault?.();
    if (!this.currentUser) {
      this.router.transitionTo("login");
      return;
    }
    if (!this.canSubmit || !this.topicId) {
      return;
    }
    const body = this.draft.trim();
    const atMs = Math.round(this.currentSeconds * 1000);
    this.sending = true;
    this.draft = "";
    try {
      const row = await this.session?.send(
        { body, atMs, style: this.style, color: this.color },
        { layer: this.layer }
      );
      if (row) {
        // 发完就收起列表：不然面板还盖在画面上，看不到刚发出去的那条弹幕
        this.showList = false;
      }
    } finally {
      this.sending = false;
      this.resumeAfterInput();
    }
  }

  // 弹幕上点一下：举报 / 删除
  @action
  openDanmakuMenu(row, event) {
    if (!row) {
      return;
    }
    const host = this.element || document.querySelector(".kpv");
    const hostRect = host?.getBoundingClientRect();
    const rect = event?.currentTarget?.getBoundingClientRect?.();
    const width = 220;
    const height = 150;
    const centerX =
      rect && hostRect ? rect.x - hostRect.x + rect.width / 2 : 120;
    const rawTop = rect && hostRect ? rect.y - hostRect.y + rect.height + 8 : 8;
    this.menuAt = {
      left: Math.min(
        Math.max(8, centerX - width / 2),
        Math.max(8, (hostRect?.width || 320) - width - 8)
      ),
      top: Math.min(
        Math.max(8, rawTop),
        Math.max(8, (hostRect?.height || 240) - height - 8)
      ),
    };
    this.submenu = null;
    this.selected = row;
    if (this.player?.playing) {
      this.player.pause();
    }
  }

  @action
  closeDanmakuMenu() {
    this.selected = null;
    this.submenu = null;
  }

  @action
  backDanmakuMenu() {
    this.submenu = null;
  }

  @action
  showReport() {
    this.submenu = "report";
  }

  @action
  showDelete() {
    this.submenu = "delete";
  }

  @action
  async reportDanmaku(event) {
    const row = this.selected;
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
    const row = this.selected;
    if (!row) {
      return;
    }
    const ok = await this.session?.remove(row);
    if (ok) {
      this.closeDanmakuMenu();
    }
  }

  // 合集抽屉（窄屏）
  @action
  toggleSheet() {
    this.sheetOpen = !this.sheetOpen;
    this.dragY = 0;
    document.documentElement.classList.toggle("kpv-sheet-open", this.sheetOpen);
  }

  @action
  closeSheet() {
    if (!this.sheetOpen) {
      return;
    }
    this.sheetOpen = false;
    this.dragY = 0;
    document.documentElement.classList.remove("kpv-sheet-open");
  }

  @action
  listCurrentMs() {
    return Math.round(this.currentSeconds * 1000);
  }

  /** 换集 / 换源时先回到 16:9，再由注册回调覆盖。 */
  #resetAspect() {
    this.#aspectToken++;
    this.aspect = DEFAULT_ASPECT;
  }

  async #refineYoutubeAspect() {
    const video = this.current;
    const token = this.#aspectToken;
    const resolved = await resolveYoutubeAspect(video?.videoId);
    if (!resolved || token !== this.#aspectToken || this.current !== video) {
      return;
    }
    this.aspect = resolved;
    this.layer?.setOptions({});
  }

  /**
   * 换播放器只在这一处：先拆掉旧的，再装新的。
   * 漂移的 100ms 计时器读的是适配层的统一接口，组件不再自己判断是哪种源。
   */
  // 每一集的播放地址：YouTube 走官方 embed（要 enablejsapi 才能读进度），
  // B 站走自己的 player.html。
  #embedFor(ep) {
    if (ep.kind === "youtube" && ep.video_id) {
      return `https://www.youtube-nocookie.com/embed/${ep.video_id}?rel=0&enablejsapi=1&origin=${encodeURIComponent(window.location.origin)}`;
    }
    if (ep.kind === "bilibili" && ep.video_id) {
      const param = ep.video_id.startsWith("av")
        ? `aid=${ep.video_id.slice(2)}`
        : `bvid=${ep.video_id}`;
      return `https://player.bilibili.com/player.html?${param}&high_quality=1&autoplay=0`;
    }
    return null;
  }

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
    this.player?.destroy?.();
    this.player = null;
  }

  <template>
    {{#if this.visible}}
      <div
        class="kpv"
        data-video-index={{this.index}}
        {{didInsert this.markPage}}
        {{willDestroy this.unmarkPage}}
      >
        <div
          class="kpv__stage {{if this.biliFullscreenOn 'is-fullscreen'}}"
          style={{this.aspectStyle}}
        >
          {{#if this.current}}
            {{#if this.current.src}}
              <video
                class="kpv__video"
                controls
                key={{concat "topic-" this.index}}
                playsinline
                preload="metadata"
                src={{this.current.src}}
                {{didInsert this.registerVideo}}
              ></video>
            {{else if (eq this.current.kind "youtube")}}
              {{! 官方 IFrame API 需要自己建播放器节点，这里只给挂载点 }}
              <div
                class="kpv__frame kpv__frame--yt"
                key={{concat "topic-yt-" this.index}}
                {{didInsert this.registerYoutubeHost}}
              ></div>
            {{else}}
              <iframe
                allow="autoplay; fullscreen *; picture-in-picture"
                allowfullscreen
                class="kpv__frame"
                frameborder="0"
                key={{concat "topic-frame-" this.index}}
                src={{this.current.embed}}
                title={{i18n "video_room.video_frame_title"}}
                {{didInsert this.registerFrame}}
              ></iframe>
            {{/if}}
          {{/if}}

          <div class="kpv__danmaku" {{didInsert this.registerLayer}}></div>

          {{! B 站：它自带的那颗全屏只铺满自家网页，等于没用。
              这里贴一块透明命中区盖住它，点击时对 iframe 本身调全屏
              （浏览器铺满整屏、无地址栏，B 站自己切到全屏样式）。
              只在触屏上出：桌面用 B 站自带那颗就够。 }}
          {{#if this.showBilibiliFullscreen}}
            <button
              aria-label={{i18n "video_room.fullscreen"}}
              class="kpv__fs kpv__fs--bili"
              title={{i18n "video_room.fullscreen"}}
              type="button"
              {{on "click" this.toggleBilibiliFullscreen}}
            ></button>
          {{/if}}

          {{#if this.selected}}
            <div class="kpv__dm-menu" role="dialog" style={{this.menuStyle}}>
              <div class="kpv__dm-head">
                <span>{{this.selected.username}}</span>
                <span>{{this.selectedAt}}</span>
              </div>
              <p class="kpv__dm-text">{{this.selected.body}}</p>

              {{#if (eq this.submenu "report")}}
                <div class="kpv__dm-chips">
                  {{#each this.flagReasons as |reason|}}
                    <button
                      class="kpv__dm-chip"
                      data-value={{reason.value}}
                      type="button"
                      {{on "click" this.reportDanmaku}}
                    >
                      {{reason.label}}
                    </button>
                  {{/each}}
                </div>
              {{else if (eq this.submenu "delete")}}
                <div class="kpv__dm-chips">
                  <button
                    class="kpv__dm-chip is-danger"
                    type="button"
                    {{on "click" this.deleteDanmaku}}
                  >
                    {{i18n "video_room.delete_yes"}}
                  </button>
                  <button
                    class="kpv__dm-chip"
                    type="button"
                    {{on "click" this.backDanmakuMenu}}
                  >
                    {{i18n "video_room.cancel"}}
                  </button>
                </div>
              {{else}}
                <div class="kpv__dm-actions">
                  <button
                    class="kpv__dm-action"
                    type="button"
                    {{on "click" this.showReport}}
                  >
                    {{dIcon "flag"}}<span>{{i18n "video_room.report"}}</span>
                  </button>
                  {{#if this.selected.can_delete}}
                    <button
                      class="kpv__dm-action is-danger"
                      type="button"
                      {{on "click" this.showDelete}}
                    >
                      {{dIcon "trash-alt"}}<span>{{i18n
                          "video_room.remove"
                        }}</span>
                    </button>
                  {{/if}}
                  <button
                    class="kpv__dm-action"
                    type="button"
                    {{on "click" this.closeDanmakuMenu}}
                  >
                    {{dIcon "xmark"}}<span>{{i18n "video_room.cancel"}}</span>
                  </button>
                </div>
              {{/if}}
            </div>
          {{/if}}
        </div>

        {{#if this.danmakuAvailable}}
          <form class="kpv__bar" {{on "submit" this.send}}>
            <button
              class="kpv__dot"
              style={{this.dotStyle}}
              title={{i18n "video_room.danmaku_color"}}
              type="button"
              {{on "click" this.togglePalette}}
            ></button>
            <input
              class="kpv__input"
              maxlength={{this.maxLength}}
              placeholder={{i18n "video_room.danmaku_placeholder"}}
              type="text"
              value={{this.draft}}
              {{on "focus" this.focusInput}}
              {{on "blur" this.blurInput}}
              {{on "input" this.updateDraft}}
            />
            <button
              class="kpv__send"
              disabled={{not this.canSubmit}}
              type="submit"
            >
              {{i18n "video_room.send"}}
            </button>
            {{! 有弹幕时这颗键显示条数，没有才显示纯图标（跟沉浸页同一套） }}
            <button
              class="kpv__tool kpv__tool--dm {{if this.danmakuOn 'is-on'}}"
              title={{i18n "video_room.danmaku"}}
              type="button"
              {{on "click" this.toggleDanmaku}}
            >
              {{dIcon "comment-dots"}}
              {{#if this.danmakuRows.length}}
                <span class="kpv__tool-count">{{this.danmakuRows.length}}</span>
              {{/if}}
            </button>
            <button
              class="kpv__tool {{if this.showList 'is-on'}}"
              title={{i18n "video_room.danmaku_list"}}
              type="button"
              {{on "click" this.toggleList}}
            >
              {{dIcon "list"}}
            </button>
            <button
              class="kpv__tool {{if this.showSettings 'is-on'}}"
              title={{i18n "video_room.danmaku_settings"}}
              type="button"
              {{on "click" this.toggleSettings}}
            >
              {{dIcon "gear"}}
            </button>
          </form>

          {{! 点色点同时给出「弹幕形态」与「颜色」两组：形态在沉浸式那边一直是这个位置 }}
          {{#if this.showPalette}}
            <div class="kpv__palette">
              <div class="kpv__palette-row">
                <span class="kpv__palette-label">{{i18n
                    "video_room.danmaku_style"
                  }}</span>
                <div class="kpv__styles">
                  {{#each this.styleOptions as |item|}}
                    <button
                      class="kpv__style
                        {{if (eq item.value this.style) 'is-selected'}}"
                      type="button"
                      {{on "click" (fn this.pickStyle item.value)}}
                    >
                      {{item.label}}
                    </button>
                  {{/each}}
                </div>
              </div>

              <div class="kpv__palette-row">
                <span class="kpv__palette-label">{{i18n
                    "video_room.danmaku_color"
                  }}</span>
                <div class="kpv__swatches">
                  {{#each this.palette as |value|}}
                    <button
                      class="kpv__swatch
                        {{if (eq value this.color) 'is-selected'}}"
                      style={{this.swatchStyle value}}
                      type="button"
                      {{on "click" (fn this.pickColor value)}}
                    ></button>
                  {{/each}}
                </div>
              </div>
            </div>
          {{/if}}

          {{! 列表浮在弹幕条上方（照 LightSNS），不往下撑开页面 }}
          <div class="kpv__list-anchor">
            <VideoRoomDanmakuList
              @baseUrl={{this.listBaseUrl}}
              @getCurrentMs={{this.listCurrentMs}}
              @onChanged={{this.reloadDanmaku}}
              @onSeek={{this.seekTo}}
              @open={{this.showList}}
              @session={{this.session}}
            />
          </div>

          {{#if this.showSettings}}
            <div class="kpv__settings">
              <div class="kpv__setting-row">
                <span class="kpv__setting-name">{{i18n
                    "video_room.opacity"
                  }}</span>
                <span class="kpv__setting-value">{{this.opacity}}%</span>
              </div>
              <input
                class="kpv__slider"
                max="100"
                min="20"
                type="range"
                value={{this.opacity}}
                {{on "input" this.setOpacity}}
              />

              <div class="kpv__setting-row">
                <span class="kpv__setting-name">{{i18n
                    "video_room.speed"
                  }}</span>
                <span class="kpv__setting-value">{{this.speed}}%</span>
              </div>
              <input
                class="kpv__slider"
                max="200"
                min="50"
                type="range"
                value={{this.speed}}
                {{on "input" this.setSpeed}}
              />

              <div class="kpv__setting-row">
                <span class="kpv__setting-name">{{i18n
                    "video_room.area"
                  }}</span>
              </div>
              <div class="kpv__area-btns">
                {{#each this.areaOptions as |option|}}
                  <button
                    class="kpv__area-btn
                      {{if (eq option.value this.area) 'is-selected'}}"
                    type="button"
                    {{on "click" (fn this.setArea option.value)}}
                  >
                    {{option.label}}
                  </button>
                {{/each}}
              </div>
            </div>
          {{/if}}
        {{/if}}

        {{#if this.hasCollection}}
          {{! 宽屏：播放器下面一排分集胶囊 }}
          <div class="kpv-pills">
            {{#each this.pills as |pill|}}
              <button
                class="kpv-pill {{if pill.active 'is-active'}}"
                title={{pill.title}}
                type="button"
                {{on "click" (fn this.select pill.index)}}
              >
                <span class="kpv-pill__n">{{pill.label}}</span>
                <span class="kpv-pill__t">{{pill.title}}</span>
              </button>
            {{/each}}
          </div>

          {{! 窄屏：一条合集条，点开从底部升起抽屉 }}
          <section class="kpv-coll {{if this.sheetOpen 'is-open'}}">
            <button
              class="kpv-coll__bar"
              type="button"
              {{on "click" this.toggleSheet}}
            >
              <span
                class="kpv-coll__bar-thumb
                  {{unless this.currentItem.cover 'is-empty'}}"
              >
                {{#if this.currentItem.cover}}
                  <img alt="" loading="lazy" src={{this.currentItem.cover}} />
                {{else}}
                  {{dIcon "play"}}
                {{/if}}
              </span>
              <span class="kpv-coll__bar-text">
                <span class="kpv-coll__bar-title">{{i18n
                    "video_room.collection"
                  }}
                  ·
                  {{this.videos.length}}</span>
                <span class="kpv-coll__bar-sub">{{this.currentNumber}}
                  ·
                  {{this.currentItem.name}}</span>
              </span>
              {{dIcon "chevron-up"}}
            </button>

            <div
              class="kpv-coll__backdrop"
              role="presentation"
              {{on "click" this.closeSheet}}
            ></div>

            <div
              class="kpv-coll__sheet"
              style={{this.sheetStyle}}
              {{this.sheetGestures}}
            >
              <div class="kpv-coll__handle"></div>
              <header class="kpv-coll__head">
                <span class="kpv-coll__title">{{i18n
                    "video_room.collection"
                  }}</span>
                <span class="kpv-coll__count">{{this.videos.length}}</span>
                <button
                  class="kpv-coll__close"
                  title={{i18n "video_room.collapse"}}
                  type="button"
                  {{on "click" this.closeSheet}}
                >
                  {{dIcon "xmark"}}
                </button>
              </header>
              <div class="kpv-coll__list">
                {{#each this.items key="index" as |item|}}
                  <button
                    class="kpv-coll__item {{if item.active 'is-current'}}"
                    type="button"
                    {{on "click" (fn this.select item.index)}}
                  >
                    <span
                      class="kpv-coll__thumb {{unless item.cover 'is-empty'}}"
                    >
                      {{#if item.cover}}
                        <img alt="" loading="lazy" src={{item.cover}} />
                      {{else}}
                        {{dIcon "play"}}
                      {{/if}}
                    </span>
                    <span class="kpv-coll__meta">
                      <span class="kpv-coll__name">{{item.name}}</span>
                      <span class="kpv-coll__sub">{{item.sub}}</span>
                    </span>
                  </button>
                {{/each}}
              </div>
            </div>
          </section>
        {{/if}}
      </div>
    {{/if}}
  </template>
}
