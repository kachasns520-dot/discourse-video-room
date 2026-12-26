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
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import { DanmakuSnapshot, ROW_HEIGHT } from "../lib/danmaku-data.js";

// 等 session 首屏请求的上限。超过就当作失败，让 UI 显示重试，不是无限转圈。
const LOAD_WAIT_MS = 8000;
const WINDOW_CHUNK = 4;

/**
 * 列表要从哪个分钟开始加载。
 *
 * 优先用定位点那一分钟；它没弹幕（或者根本没有这一分钟）就往后找最近的一个，
 * 再往前找。全空就返回原值（列表本来就是空的）。
 * 不这么做的话，播放到没弹幕的时段再开列表，会拉回一个空分钟，
 * 界面就表现为「计数有几百条，列表一条也没有」。
 */
function nearestLoadedMinute(snapshot, minute) {
  if (snapshot.buckets.some((b) => b.minute === minute && b.count > 0)) {
    return minute;
  }
  let after = null;
  let before = null;
  for (const bucket of snapshot.buckets) {
    if (bucket.count <= 0) {
      continue;
    }
    if (bucket.minute > minute && (after === null || bucket.minute < after)) {
      after = bucket.minute;
    }
    if (bucket.minute < minute && (before === null || bucket.minute > before)) {
      before = bucket.minute;
    }
  }
  return after ?? before ?? minute;
}

/**
 * 找到一个现在真能画出东西的索引。
 *
 * 远端快照模式下，scrollTop 落在没加载的分钟上时 index 会指向一片空白。
 * 从 index 往前找第一个有数据的位置；前面都没有就往回找。
 */
function firstRenderableIndex(snapshot, index, total) {
  const from = Math.min(Math.max(index, 0), Math.max(total - 1, 0));
  for (let i = from; i < total; i++) {
    if (snapshot.rowAt(i)) {
      return i;
    }
  }
  for (let i = from; i >= 0; i--) {
    if (snapshot.rowAt(i)) {
      return i;
    }
  }
  return from;
}

/**
 * 弹幕列表。
 *
 * 照 LightSNS 的 PC 版做：弹幕条最右边一颗「列表」键，点开在输入条上方浮出面板，
 * 表头「时间 / 弹幕内容 / 发送者 / 发送时间」（发送者是官方没有、按我们要的加的）。
 *
 * 为什么要有它：跨域 iframe（YouTube / B 站）上收不到父页鼠标事件，
 * 画面里的弹幕点不了，所以那两种源的举报 / 删除只能从这里做。
 *
 * 每行一定有可点的动作键：自己的弹幕是删除，别人的是举报；
 * 没登录时照样显示，点了去登录页（不要因为没登录就什么都不显示，
 * 那样看着像列表坏了）。
 */
export default class VideoRoomDanmakuList extends Component {
  @service currentUser;
  @service router;
  @service appEvents;

  @tracked busyId = null;
  // 举报二级：先选原因，不猜一个直接提交
  @tracked reportRowId = null;
  // 点弹幕内容删自己的那条：先要一次确认，别点一下就没了
  @tracked confirmRowId = null;
  // 点弹幕内容弹出的动作菜单（与画面里点弹幕同一套）
  @tracked menuRowId = null;
  // 浮层挂在哪一行：{ row, index }。index 用来算浮层的纵向位置。
  @tracked popover = null;

  @tracked snapshot = null;
  @tracked revision = 0;
  @tracked windowStart = 0;
  @tracked windowEnd = 0;
  @tracked viewportHeight = 240;
  @tracked pendingCount = 0;
  @tracked loading = false;
  @tracked error = false;
  // 自动跟随播放进度：面板开着时对一次表，当前那条快出可视区才滚。
  @tracked following = true;
  @tracked activeIndex = -1;
  scrollTop = 0;
  followTimer = null;
  // 上一次由我们设定的 scrollTop：差值一大就说明是用户自己滑的
  programmaticTop = -1;
  programmaticAt = 0;
  locateSerial = 0;
  cadence = 0;
  lastSeenMs = null;
  idleTicks = 0;
  animRaf = null;
  animating = false;
  locating = false;
  intentHandler = null;
  keyHandler = null;
  visHandler = null;
  pending = new Map();
  generation = 0;
  raf = null;
  element = null;
  activeSession = null;
  scrollHandler = null;
  visibleTimer = null;
  loadingVisible = false;
  pendingVisible = false;
  visibleStart = -1;
  visibleEnd = -1;

  get total() {
    return this.snapshot?.total || 0;
  }

  get spacerStyle() {
    return trustHTML(`height: ${this.total * ROW_HEIGHT}px;`);
  }

  get rows() {
    const revision = this.revision;
    const start = this.windowStart;
    const end = this.windowEnd;
    return Array.from({ length: Math.max(0, end - start) }, (_, offset) => {
      const index = start + offset;
      const row = this.snapshot.rowAt(index);
      return {
        index,
        row,
        revision,
        key: row ? `row-${row.id}` : `slot-${index}`,
        style: trustHTML(`top: ${index * ROW_HEIGHT}px;`),
      };
    });
  }

  get open() {
    return !!this.args.open;
  }

  get flagReasons() {
    return [
      { value: "off_topic", label: i18n("video_room.flag_off_topic") },
      { value: "inappropriate", label: i18n("video_room.flag_inappropriate") },
      { value: "spam", label: i18n("video_room.flag_spam") },
    ];
  }

  get canUseMenu() {
    return !!this.currentUser;
  }

  // 点弹幕内容：弹跟「点画面上一条弹幕」同一套动作（举报 / 删除 / 取消）。
  // 原来这里只是把行尾那颗小键的动作重做了一遍，看着就像「没有举报」。
  get popoverRow() {
    const row = this.popover?.row;
    if (!row) {
      return null;
    }
    const ids = [this.menuRowId, this.confirmRowId, this.reportRowId];
    return ids.includes(row.id) ? row : null;
  }

  get popoverStyle() {
    return trustHTML(
      `top: ${((this.popover?.index ?? 0) + 1) * ROW_HEIGHT}px;`
    );
  }

  @action
  async mount(element) {
    this.element = element;
    this.activeSession = this.args.session;
    this.activeUrl = this.args.baseUrl;
    // 把「定位到当前进度」与「重试」的入口交给外面：面板顶栏那颗按钮要调它。
    // 方法本身、以及它内部的重试兜底逻辑一行都没改，只是多了一个调用方。
    this.args.registerControls?.({
      locate: () => this.currentPosition(),
      retry: () => this.retry(),
    });
    this.generation++;
    this.pending = new Map();
    this.pendingCount = 0;
    this.listener = (row) => {
      if (!this.snapshot || row.id > this.snapshot.id) {
        this.pending.set(row.id, row);
        this.pendingCount = this.pending.size;
      }
    };
    this.activeSession?.listeners.add(this.listener);
    // 换屏换集都会走到这里。上一个 observer 必须断开：
    // 不然每次滑一屏就多一个，全部盯着同一个元素，滑几屏之后一卡一卡的。
    this.resizeObserver?.disconnect();
    this.resizeObserver = new ResizeObserver(() => {
      this.viewportHeight = element.clientHeight || 240;
      this.updateWindow();
    });
    this.resizeObserver.observe(element);
    this.scrollHandler = () => this.onScroll();
    element.addEventListener("scroll", this.scrollHandler, { passive: true });
    await this.refreshSnapshot(this.args.getCurrentMs?.() || 0);
    // 首屏那次滚动是 refreshSnapshot 干的，别把它当成用户自己滑的
    this.programmaticTop = element.scrollTop;
    this.programmaticAt = Date.now();
    this.updateWindow();
    this.following = true;
    this.attachIntent(element);
    this.visHandler = () => this.syncSampling();
    document.addEventListener("visibilitychange", this.visHandler);
    this.syncSampling();
  }

  @action
  async updateSession() {
    if (
      this.activeSession !== this.args.session ||
      this.activeUrl !== this.args.baseUrl
    ) {
      const element = this.element;
      this.unmount();
      await this.mount(element);
    }
  }

  @action
  unmount() {
    this.generation++;
    this.stopSampling();
    this.cancelAutoScroll();
    this.detachIntent();
    if (this.visibleTimer) {
      clearTimeout(this.visibleTimer);
      this.visibleTimer = null;
    }
    if (this.scrollHandler) {
      this.element?.removeEventListener("scroll", this.scrollHandler);
      this.scrollHandler = null;
    }
    this.loadingVisible = false;
    this.pendingVisible = false;
    this.visibleStart = -1;
    this.visibleEnd = -1;
    this.windowStart = 0;
    this.windowEnd = 0;
    if (this.visHandler) {
      document.removeEventListener("visibilitychange", this.visHandler);
      this.visHandler = null;
    }
    cancelAnimationFrame(this.raf);
    this.resizeObserver?.disconnect();
    this.activeSession?.listeners.delete(this.listener);
    this.activeSession = null;
    this.element = null;
    this.snapshot = null;
  }

  async refreshSnapshot(ms, anchor) {
    const serial = (this.refreshSerial = (this.refreshSerial || 0) + 1);
    const generation = this.generation;
    const session = this.activeSession;
    if (!session) {
      return;
    }
    this.loading = !session.complete;
    this.error = false;
    try {
      // 首屏那一次请求还在路上就等它；到齐后多数视频整段都在内存里，直接用。
      // 等的时候给个上限：滑得快时上一屏的 session 可能已经被 destroy，
      // loadPromise 永远不 resolve（#load 里 generation 不匹配就 return）。
      // 没这个上限的话列表就永远停在 loading 上，看着像「列表不见了」。
      await Promise.race([
        session.loadPromise,
        new Promise((resolve) => setTimeout(resolve, LOAD_WAIT_MS)),
      ]);
      if (generation !== this.generation || serial !== this.refreshSerial) {
        return;
      }
      // session 已经死了（被换掉后 destroy）：直接走失败分支，让 UI 显示重试，
      // 而不是拿一份空数据画出一个「零条弹幕」的假列表。
      if (session.destroyed) {
        throw new Error("danmaku session replaced");
      }
      const minute = Math.floor((anchor?.at_ms ?? ms) / 60000);
      let snapshot;
      if (session.complete) {
        let id = session.snapshotId;
        for (const row of session.rows) {
          id = Math.max(id, row.id);
        }
        snapshot = DanmakuSnapshot.fromRows(session.rows, id);
      } else {
        // 超大视频才走这条：固定水位的远端快照，按分钟取。
        this.loading = true;
        snapshot = await session.createSnapshot();
        // 不能只拉当前这一分钟：如果播放位置正好落在没有弹幕的分钟，
        // 那一分钟是空的，后面的 indexAt / loadVisible 都把位置算在空档上，
        // 结果就是「计数 913、列表 0 行」。
        // 定位点没弹幕时往前找最近一个有弹幕的分钟，把列表落在那里。
        await snapshot.ensureMinute(nearestLoadedMinute(snapshot, minute));
      }
      if (generation !== this.generation || serial !== this.refreshSerial) {
        return;
      }
      this.snapshot = snapshot;
      this.visibleStart = -1;
      this.visibleEnd = -1;
      this.closeRowMenu();
      for (const id of this.pending.keys()) {
        if (id <= snapshot.id) {
          this.pending.delete(id);
        }
      }
      this.pendingCount = this.pending.size;
      let index = snapshot.indexAt(anchor?.at_ms ?? ms);
      if (anchor?.id) {
        const bucket = snapshot.buckets.find((b) => b.minute === minute);
        const offset = snapshot.loaded
          .get(minute)
          ?.findIndex((row) => row.id === anchor.id);
        if (bucket && offset >= 0) {
          index = bucket.start + offset;
        }
      } else if (snapshot.total > 0 && !snapshot.rowAt(index)) {
        // 算出来的位置落在还没加载的分钟上：把 index 拉到最近一个能画出东西的位置，
        // 否则滚动条停在一片空白，看着像「列表不见了」。
        // （远端快照模式下，未加载不是错误，只是还没取。）
        index = firstRenderableIndex(snapshot, index, this.total);
      }
      requestAnimationFrame(() => {
        if (
          generation !== this.generation ||
          serial !== this.refreshSerial ||
          !this.element
        ) {
          return;
        }
        this.programmaticTop = index * ROW_HEIGHT + (anchor?.offset || 0);
        this.programmaticAt = Date.now();
        this.element.scrollTop = this.programmaticTop;
        this.scrollTop = this.element.scrollTop;
        this.visibleStart = -1;
        this.visibleEnd = -1;
        this.updateWindow();
        this.loadVisible();
      });
    } catch {
      if (generation === this.generation && serial === this.refreshSerial) {
        this.error = true;
      }
    } finally {
      if (generation === this.generation && serial === this.refreshSerial) {
        this.loading = false;
      }
    }
  }

  startSampling() {
    this.setCadence(500);
  }

  stopSampling() {
    if (this.followTimer) {
      clearInterval(this.followTimer);
      this.followTimer = null;
    }
  }

  // 播放状态、可见性、开关变化都从这里同步：条件不满足时定时器一个都不留。
  syncSampling() {
    if (this.open && !document.hidden) {
      this.setCadence(this.cadence || 500);
    } else {
      this.cadence = 0;
      this.stopSampling();
    }
  }

  setCadence(interval) {
    if (this.followTimer && this.cadence === interval) {
      return;
    }
    this.stopSampling();
    this.cadence = interval;
    if (interval && this.open && !document.hidden) {
      this.followTimer = setInterval(() => this.followTick(), interval);
    }
  }

  followTick() {
    if (!this.following || !this.snapshot) {
      return;
    }
    const ms = this.args.getCurrentMs?.();
    if (ms == null) {
      return;
    }
    // 暂停 / 缓冲时进度不动：连续两拍没变就降到 2 秒一拍，
    // 恢复了立刻回到 500ms。跨域 iframe 读不到 video，只能这样判。
    if (ms === this.lastSeenMs) {
      this.idleTicks += 1;
    } else {
      this.idleTicks = 0;
      this.lastSeenMs = ms;
    }
    this.setCadence(this.idleTicks >= 2 ? 2000 : 500);
    this.prefetchAhead(ms);
    this.locateAt(ms);
  }

  /**
   * 下一分钟的静默预取。
   * 播放到本分钟只剩 15 秒时提前把下一分钟取回来，
   * 正常播放跨分钟就不会出现「先粗跳再精跳」。
   */
  prefetchAhead(ms) {
    const snapshot = this.snapshot;
    if (!snapshot) {
      return;
    }
    const minute = Math.floor(ms / 60000);
    const next = minute + 1;
    if ((minute + 1) * 60000 - ms > 15000) {
      return;
    }
    if (!snapshot.buckets.some((b) => b.minute === next)) {
      return;
    }
    if (snapshot.loaded.has(next) || snapshot.loading.has(next)) {
      return;
    }
    const run = () => snapshot.ensureMinute(next).catch(() => {});
    if (window.requestIdleCallback) {
      window.requestIdleCallback(run, { timeout: 1500 });
    } else {
      setTimeout(run, 32);
    }
  }

  /**
   * 定位到某一毫秒。
   *
   * 关键点：目标分钟还没加载时先等数据、视图原地不动，
   * 数据到位后只写一次 scrollTop —— 不会先粗跳一下再精跳。
   */
  async locateAt(ms, { animate = false } = {}) {
    const snapshot = this.snapshot;
    const element = this.element;
    if (!snapshot || !element) {
      return;
    }
    const serial = (this.locateSerial = (this.locateSerial || 0) + 1);
    const minute = Math.floor(ms / 60000);
    const bucket = snapshot.buckets.some((b) => b.minute === minute);
    if (bucket && !snapshot.loaded.has(minute)) {
      this.locating = true;
      try {
        await snapshot.ensureMinute(minute);
      } catch {
        // 取不到就保持当前视图，别把列表甩到一片空白
      }
      this.locating = false;
      if (serial !== this.locateSerial || !this.element) {
        return;
      }
    }

    const index = snapshot.indexAt(ms);
    if (index !== this.activeIndex) {
      this.activeIndex = index;
    }

    const viewport = element.clientHeight || this.viewportHeight || 240;
    const top = index * ROW_HEIGHT;
    const current = element.scrollTop;
    const outside =
      top < current + ROW_HEIGHT * 2 ||
      top > current + viewport - ROW_HEIGHT * 2;
    if (!outside && !animate) {
      return;
    }
    const max = Math.max(0, element.scrollHeight - viewport);
    const target = Math.max(0, Math.min(top - viewport / 2, max));
    if (animate) {
      this.animateScrollTo(target);
    } else {
      this.setScrollTop(target);
    }
  }

  setScrollTop(target) {
    const element = this.element;
    if (!element) {
      return;
    }
    this.programmaticTop = target;
    this.programmaticAt = Date.now();
    element.scrollTop = target;
    this.scrollTop = element.scrollTop;
    this.updateWindow();
    this.loadVisible();
  }

  // 自己写缓动，不用 scrollTo({ behavior: "smooth" })：
  // 浏览器那套没法逐帧控制，也分不清「我们滚的」和「用户滚的」。
  animateScrollTo(target) {
    const element = this.element;
    if (!element) {
      return;
    }
    this.cancelAutoScroll();
    const from = element.scrollTop;
    const distance = target - from;
    if (Math.abs(distance) < 4) {
      this.setScrollTop(target);
      return;
    }
    const duration = 200;
    const startedAt = performance.now();
    const step = (now) => {
      if (!this.element) {
        this.animRaf = null;
        this.animating = false;
        return;
      }
      const progress = Math.min(1, (now - startedAt) / duration);
      const eased = 1 - Math.pow(1 - progress, 3);
      this.animating = true;
      this.programmaticTop = from + distance * eased;
      this.programmaticAt = Date.now();
      element.scrollTop = this.programmaticTop;
      this.updateWindow();
      if (progress < 1) {
        this.animRaf = requestAnimationFrame(step);
      } else {
        this.animRaf = null;
        this.animating = false;
        this.scrollTop = element.scrollTop;
        this.loadVisible();
      }
    };
    this.animRaf = requestAnimationFrame(step);
  }

  cancelAutoScroll() {
    if (this.animRaf) {
      cancelAnimationFrame(this.animRaf);
      this.animRaf = null;
    }
    this.animating = false;
  }

  // 显式意图：轮子 / 手指 / 指针一碰就立刻交还控制权，0 延迟。
  attachIntent(element) {
    this.intentHandler = () => this.grabControl();
    this.keyHandler = (event) => {
      if (
        ["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End"].includes(
          event.key
        )
      ) {
        this.grabControl();
      }
    };
    element.addEventListener("wheel", this.intentHandler, { passive: true });
    element.addEventListener("touchstart", this.intentHandler, {
      passive: true,
    });
    element.addEventListener("pointerdown", this.intentHandler, {
      passive: true,
    });
    element.addEventListener("keydown", this.keyHandler);
  }

  detachIntent() {
    const element = this.element;
    if (!element || !this.intentHandler) {
      return;
    }
    element.removeEventListener("wheel", this.intentHandler);
    element.removeEventListener("touchstart", this.intentHandler);
    element.removeEventListener("pointerdown", this.intentHandler);
    element.removeEventListener("keydown", this.keyHandler);
    this.intentHandler = null;
    this.keyHandler = null;
  }

  grabControl() {
    this.cancelAutoScroll();
    if (this.following) {
      this.following = false;
    }
  }

  @action
  resumeFollow() {
    this.following = true;
    const ms = this.args.getCurrentMs?.();
    if (ms != null) {
      this.locateAt(ms, { animate: true });
    }
    this.syncSampling();
  }

  updateWindow() {
    const element = this.element;
    if (!element) {
      return;
    }
    const top = element.scrollTop;
    this.scrollTop = top;
    const total = this.total;
    const first = Math.max(0, Math.floor(top / ROW_HEIGHT) - 8);
    const last = Math.ceil((top + this.viewportHeight) / ROW_HEIGHT) + 8;
    // 8 行一组对齐：同一组内滑动不触发 Ember 重算。
    // 行仍然按原生 scroll 自己移动，窗口边界只负责补上下 overscan。
    const start = Math.floor(first / WINDOW_CHUNK) * WINDOW_CHUNK;
    const end = Math.min(total, Math.ceil(last / WINDOW_CHUNK) * WINDOW_CHUNK);
    if (start !== this.windowStart || end !== this.windowEnd) {
      this.windowStart = start;
      this.windowEnd = end;
    }
  }

  scheduleVisibleLoad() {
    if (this.visibleTimer) {
      clearTimeout(this.visibleTimer);
    }
    // 惯性甩动期间只更新窗口，不解析/合并分钟桶；停稳后再补数据。
    this.visibleTimer = setTimeout(() => {
      this.visibleTimer = null;
      this.loadVisible();
    }, 100);
  }

  @action
  onScroll() {
    if (this.raf) {
      return;
    }
    this.raf = requestAnimationFrame(() => {
      this.raf = null;
      if (!this.element) {
        return;
      }
      // 自己写的缓动期间，每一帧都是我们设的值；这时不判「用户滑了」。
      // 意图事件已经在上游把 following 关掉了，这里只是兜底
      // （拖原生滚动条、浏览器滚动锚定修正这类没有意图事件的滚动）。
      if (
        !this.animating &&
        Date.now() - this.programmaticAt > 400 &&
        Math.abs(this.element.scrollTop - this.programmaticTop) > 24
      ) {
        this.following = false;
      }
      this.updateWindow();
      this.scheduleVisibleLoad();
    });
  }

  async loadVisible(force = false) {
    const snapshot = this.snapshot;
    if (!snapshot) {
      return;
    }
    if (this.loadingVisible) {
      this.pendingVisible = true;
      return;
    }
    const start = Math.max(0, Math.floor(this.scrollTop / ROW_HEIGHT) - 8);
    const end = Math.min(
      snapshot.total,
      start + Math.ceil(this.viewportHeight / ROW_HEIGHT) + 24
    );
    if (!force && start === this.visibleStart && end === this.visibleEnd) {
      return;
    }
    this.visibleStart = start;
    this.visibleEnd = end;
    this.loadingVisible = true;
    try {
      const added = await snapshot.ensureWindow(start, end);
      if (snapshot === this.snapshot && added) {
        this.revision++;
      }
    } catch {
      if (snapshot === this.snapshot) {
        this.error = true;
      }
    } finally {
      this.loadingVisible = false;
      if (this.pendingVisible) {
        this.pendingVisible = false;
        this.loadVisible();
      }
    }
  }

  @action
  mergePending() {
    const index = Math.floor(this.scrollTop / ROW_HEIGHT);
    const row = this.snapshot?.rowAt(index);
    const bucket = this.snapshot?.bucketAt(index);
    const anchor = {
      id: row?.id,
      at_ms: row?.at_ms ?? (bucket?.minute || 0) * 60000,
      offset: this.scrollTop % ROW_HEIGHT,
    };
    this.refreshSnapshot(anchor.at_ms, anchor);
  }

  @action
  currentPosition() {
    const ms = this.args.getCurrentMs?.() || 0;
    this.following = true;
    if (this.snapshot) {
      this.locateAt(ms, { animate: true });
      this.syncSampling();
      return;
    }
    this.refreshSnapshot(ms);
  }

  @action
  retry() {
    if (this.snapshot) {
      this.error = false;
      this.loadVisible(true);
    } else {
      this.currentPosition();
    }
  }

  timeText(ms) {
    const total = Math.max(0, Math.floor((Number(ms) || 0) / 1000));
    return Math.floor(total / 60) + ":" + String(total % 60).padStart(2, "0");
  }

  sentText(row) {
    if (!row.created_at) {
      return "";
    }
    const date = new Date(row.created_at);
    if (Number.isNaN(date.getTime())) {
      return "";
    }
    const pad = (n) => String(n).padStart(2, "0");
    // 不画年份：弹幕都是当年发的，四位年份在这张表里纯占宽度，
    // 390 宽的面板上会把日期列挤到截断。跨年的老视频还能用时/分认出先后。
    return (
      pad(date.getMonth() + 1) +
      "-" +
      pad(date.getDate()) +
      " " +
      pad(date.getHours()) +
      ":" +
      pad(date.getMinutes())
    );
  }

  // 点发送者：走核心官方那条触发（topic-header:trigger-user-card），
  // 资料卡由核心自己画，位置也由它算。不用 data-user-card 属性，
  // 因为站上的装扮插件对 [data-user-card] 有通配色规则，会把名字刷成白字阴影。
  @action
  showUserCard(row, event) {
    if (!row?.username) {
      return;
    }
    this.appEvents.trigger(
      "topic-header:trigger-user-card",
      row.username,
      event?.target,
      event
    );
    event?.preventDefault?.();
  }

  // 点时间：让外面把播放进度跳到这条弹幕的时间点。
  @action
  seek(row) {
    if (!row) {
      return;
    }
    this.args.onSeek?.(Number(row.at_ms) || 0);
  }

  @action
  openRowMenu(row, index) {
    if (!row || !this.canUseMenu) {
      return;
    }
    this.#placePopover(row, index);
    this.menuRowId = this.menuRowId === row.id ? null : row.id;
    this.reportRowId = null;
    this.confirmRowId = null;
  }

  @action
  closeRowMenu() {
    this.menuRowId = null;
    this.reportRowId = null;
    this.confirmRowId = null;
  }

  @action
  askRemove(row, index) {
    this.#placePopover(row, index);
    this.menuRowId = null;
    this.confirmRowId = row?.id ?? null;
  }

  @action
  confirmRemove(row) {
    this.confirmRowId = null;
    this.remove(row);
  }

  @action
  cancelRemove() {
    this.confirmRowId = null;
  }

  @action
  remove(row) {
    if (!row || this.busyId) {
      return;
    }
    if (!this.currentUser) {
      this.router.transitionTo("login");
      return;
    }
    this.busyId = row.id;
    const session = this.activeSession;
    const request = session
      ? session.remove(row)
      : ajax(this.args.baseUrl + "/" + row.id, { type: "DELETE" })
          .then(() => this.args.onChanged?.())
          .then(
            () => true,
            (error) => {
              popupAjaxError(error);
              return false;
            }
          );
    request
      .then((ok) => ok && this.mergePending())
      .finally(() => (this.busyId = null));
  }

  @action
  openReport(row, index) {
    if (!row) {
      return;
    }
    this.#placePopover(row, index);
    if (!this.currentUser) {
      this.router.transitionTo("login");
      return;
    }
    // 从行菜单进来的：菜单收起来，只留原因那三个键
    this.menuRowId = null;
    this.reportRowId = this.reportRowId === row.id ? null : row.id;
  }

  @action
  submitReport(row, event) {
    if (!row || this.busyId) {
      return;
    }
    const reason = event?.target?.dataset?.value || "inappropriate";
    this.busyId = row.id;
    ajax(this.args.baseUrl + "/" + row.id + "/flag", {
      type: "POST",
      data: { reason },
    })
      .then(() => {
        this.reportRowId = null;
      })
      .catch(popupAjaxError)
      .finally(() => (this.busyId = null));
  }

  #placePopover(row, index) {
    if (typeof index === "number") {
      this.popover = { row, index };
    }
  }

  <template>
    {{#if this.open}}
      <div class="dm-list">
        {{! 表头放在滚动区里、用 sticky 吸顶：
            放在外面时它的可用宽度不扣滚动条，跟每一行差 16px，列永远对不齐。 }}
        {{! 这一行只在「有新弹幕 / 出错 / 加载中」时出现，平时 0 高度。
            「定位到当前进度」已搬到面板顶栏，不再单独占一行。 }}
        {{#if (or this.pendingCount this.error this.loading)}}
          <div class="dm-list__toolbar">
            {{#if this.pendingCount}}
              <button
                disabled={{this.loading}}
                type="button"
                {{on "click" this.mergePending}}
              >{{i18n
                  "video_room.new_danmaku"
                  count=this.pendingCount
                }}</button>
            {{/if}}
            {{#if this.loading}}<span>{{i18n
                  "video_room.list_loading"
                }}</span>{{/if}}
            {{#if this.error}}<button
                type="button"
                {{on "click" this.retry}}
              >{{i18n "video_room.list_retry"}}</button>{{/if}}
          </div>
        {{/if}}
        <div class="dm-list__head">
          <span>{{i18n "video_room.time"}}</span><span>{{i18n
              "video_room.content"
            }}</span>
          <span>{{i18n "video_room.sender"}}</span><span>{{i18n
              "video_room.sent_at"
            }}</span><span></span>
        </div>
        <div
          class="dm-list__body"
          {{didInsert this.mount}}
          {{willDestroy this.unmount}}
          {{didUpdate this.updateSession @session @baseUrl}}
        >
          {{! 快照已拿到（知道总条数）但这一屏还一条都没加载出来时，
              不要让用户盯着一片空白：他刚刚看到的计数是 913，
              列表里却什么都没有，会当成「列表坏了」。 }}
          {{#if (and this.loading (not this.rows.length))}}
            <div class="dm-list__placeholder">{{i18n
                "video_room.list_loading"
              }}</div>
          {{/if}}
          <div class="dm-list__spacer" style={{this.spacerStyle}}>
            {{#each this.rows key="key" as |entry|}}
              <div class="dm-list__slot" style={{entry.style}}>
                {{#if entry.row}}
                  {{#let entry.row as |row|}}
                    <div
                      class="dm-list__row
                        {{if (eq entry.index this.activeIndex) 'is-current'}}"
                    >
                      <button
                        class="dm-list__time"
                        title={{i18n "video_room.seek_to_here"}}
                        type="button"
                        {{on "click" (fn this.seek row)}}
                      >{{this.timeText row.at_ms}}</button>
                      <button
                        class="dm-list__content"
                        disabled={{eq this.busyId row.id}}
                        title={{row.body}}
                        type="button"
                        {{on "click" (fn this.openRowMenu row entry.index)}}
                      >{{row.body}}</button>
                      {{#if row.username}}
                        <a
                          class="dm-list__sender"
                          href={{concat "/u/" row.username}}
                          {{on "click" (fn this.showUserCard row)}}
                        >{{row.username}}</a>
                      {{else}}
                        <span class="dm-list__sender"></span>
                      {{/if}}
                      <span class="dm-list__sent">{{this.sentText row}}</span>
                      {{#if (eq row.can_delete true)}}
                        <button
                          class="dm-list__action is-danger"
                          disabled={{eq this.busyId row.id}}
                          title={{i18n "video_room.remove"}}
                          type="button"
                          {{on "click" (fn this.askRemove row entry.index)}}
                        >
                          {{dIcon "trash-can"}}
                        </button>
                      {{else}}
                        <button
                          class="dm-list__action
                            {{if (eq this.reportRowId row.id) 'is-on'}}"
                          disabled={{eq this.busyId row.id}}
                          title={{i18n "video_room.report"}}
                          type="button"
                          {{on "click" (fn this.openReport row entry.index)}}
                        >
                          {{dIcon "flag"}}
                        </button>
                      {{/if}}
                    </div>

                  {{/let}}
                {{else}}
                  <div class="dm-list__row dm-list__placeholder">{{i18n
                      "video_room.list_loading"
                    }}</div>
                {{/if}}
              </div>
            {{/each}}
            {{! 整个列表只有一个动作浮层：挂在被点那一行的正下方，
              不盖住那一行，也不和行尾的举报 / 删除键挤在一起。 }}
            {{#if this.popoverRow}}
              {{#let this.popoverRow as |row|}}
                <div class="dm-list__popover" style={{this.popoverStyle}}>
                  {{#if (eq this.menuRowId row.id)}}
                    <div class="dm-list__menu">
                      <button
                        class="dm-list__menu-item"
                        type="button"
                        {{on "click" (fn this.openReport row)}}
                      >
                        {{dIcon "flag"}}<span>{{i18n
                            "video_room.report"
                          }}</span>
                      </button>
                      {{#if row.can_delete}}
                        <button
                          class="dm-list__menu-item is-danger"
                          type="button"
                          {{on "click" (fn this.askRemove row)}}
                        >
                          {{dIcon "trash-can"}}<span>{{i18n
                              "video_room.remove"
                            }}</span>
                        </button>
                      {{/if}}
                      <button
                        class="dm-list__menu-item"
                        type="button"
                        {{on "click" this.closeRowMenu}}
                      >
                        {{dIcon "xmark"}}<span>{{i18n
                            "video_room.cancel"
                          }}</span>
                      </button>
                    </div>
                  {{/if}}

                  {{#if (eq this.confirmRowId row.id)}}
                    <div class="dm-list__reasons">
                      <span class="dm-list__hint">{{i18n
                          "video_room.delete_confirm"
                        }}</span>
                      <button
                        class="dm-list__reason is-danger"
                        disabled={{eq this.busyId row.id}}
                        type="button"
                        {{on "click" (fn this.confirmRemove row)}}
                      >{{i18n "video_room.delete_yes"}}</button>
                      <button
                        class="dm-list__reason"
                        type="button"
                        {{on "click" this.cancelRemove}}
                      >{{i18n "video_room.cancel"}}</button>
                    </div>
                  {{/if}}

                  {{#if (eq this.reportRowId row.id)}}
                    <div class="dm-list__reasons">
                      {{#each this.flagReasons as |reason|}}
                        <button
                          class="dm-list__reason"
                          data-value={{reason.value}}
                          disabled={{eq this.busyId row.id}}
                          type="button"
                          {{on "click" (fn this.submitReport row)}}
                        >
                          {{reason.label}}
                        </button>
                      {{/each}}
                    </div>
                  {{/if}}
                </div>
              {{/let}}
            {{/if}}
          </div>
          {{#unless this.total}}<div class="dm-list__empty">{{i18n
                "video_room.no_danmaku"
              }}</div>{{/unless}}
        </div>
        {{#unless this.following}}
          <button
            class="dm-list__follow"
            type="button"
            {{on "click" this.resumeFollow}}
          >
            {{dIcon "arrow-down"}}<span>{{i18n
                "video_room.current_position"
              }}</span>
          </button>
        {{/unless}}
      </div>
    {{/if}}
  </template>
}
