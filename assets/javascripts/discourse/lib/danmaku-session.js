/**
 * 弹幕的读写与状态。三个页面（整屏房间、沉浸页、视频内页）共用这一份，
 * 免得同一套 load / send / 举报 / 删除 / 实时推送各写一遍。
 *
 * 只负责数据：拿到行就回调出去，画到哪一层由调用方决定。
 */

import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { DanmakuSnapshot, insertRow, MINUTE_MS } from "./danmaku-data.js";

const TICK_MS = 100;
// 首屏一次取这么多条；绝大多数视频一次就取完，列表与播放层不再追加请求。
// 服务端单次上限是 MAX_LIST = 2000（见 danmaku_controller.rb）。
// 前端一次也只拿 500 的话，天花板 913 条的视频要翻两页、
// 每页一个来回，开列表白等两倍时间。直接顶到服务端上限。
const INITIAL_LIMIT = 2000;

export default class DanmakuSession {
  /**
   * @param {{topicId:number|string, videoIndex:number}} options
   */
  constructor({ topicId, videoIndex = 0 }) {
    this.topicId = topicId;
    this.videoIndex = videoIndex;

    this.rows = [];
    this.loadedMinutes = new Set();
    this.loadingMinutes = new Map();
    this.listeners = new Set();
    // 每分钟的条数（只含有弹幕的分钟）。拿到之前为 null，此时不按分钟发请求。
    this.bucketCounts = null;
    this.snapshotId = 0;
    // 整段弹幕都已在 rows 里：列表可以直接用，不必再请求。
    this.complete = false;
    this.loadPromise = null;
    this.generation = 0;
    this.destroyed = false;
    this.canSend = false;
    this.canColor = false;
    this.palette = ["#ffffff"];
    this.maxLength = 100;

    this.onChange = null;
    this.onAppend = null;
    this.optimisticSeq = 0;
    this.channel = `/video-room/danmaku/${topicId}/${videoIndex}`;
    this.syncChannel = `/video-room/danmaku-sync/${topicId}/${videoIndex}`;
    this.messageBus = null;
    this.onSync = null;
    this.onSyncMessage = (data) => {
      if (data?.type === "danmaku_sync" && this.onSync) {
        this.onSync(data);
      }
    };
    this.owner = null;
    this.onMessage = (row) => this.#receive(row);
  }

  get url() {
    return `/video-room/danmaku/${this.topicId}/${this.videoIndex}`;
  }

  // 弹幕按钮要显示这一集的真实总数，而不是当前只加载进 rows 的那一页。
  get totalCount() {
    if (!this.bucketCounts) {
      return this.rows.length;
    }

    let total = 0;
    for (const count of this.bucketCounts.values()) {
      total += count;
    }
    return total;
  }

  /**
   * 订阅别人发的新弹幕。重复调用只保留一条订阅。
   * @param {object} messageBus `service:message-bus` 的实例
   */
  subscribe(messageBus) {
    if (this.messageBus) {
      return;
    }
    this.messageBus = messageBus;
    this.messageBus?.subscribe(this.channel, this.onMessage);
    this.messageBus?.subscribe(this.syncChannel, this.onSyncMessage);
  }

  /** 换集：换地址、清空、等下一次 load。 */
  setVideoIndex(videoIndex) {
    if (this.videoIndex === videoIndex) {
      return;
    }
    const bus = this.messageBus;
    bus?.unsubscribe(this.channel, this.onMessage);
    bus?.unsubscribe(this.syncChannel, this.onSyncMessage);
    this.messageBus = null;
    this.generation++;
    this.videoIndex = videoIndex;
    this.channel = `/video-room/danmaku/${this.topicId}/${videoIndex}`;
    this.syncChannel = `/video-room/danmaku-sync/${this.topicId}/${videoIndex}`;
    this.#reset();
    if (bus) {
      this.subscribe(bus);
    }
    this.#emit();
  }

  async request(params = {}) {
    const response = await fetch(
      `${this.url}.json?${new URLSearchParams(params)}`,
      {
        headers: { Accept: "application/json" },
        credentials: "same-origin",
      }
    );
    if (!response.ok) {
      throw new Error(`Danmaku request failed (${response.status})`);
    }
    return response.json();
  }

  /**
   * 一次请求拿到分钟计数、权限和开头的一批弹幕（服务端按 limit 截断）。
   * 不足 limit 条时整段就到齐了；超出时游标之前的分钟已完整，其余按需再取。
   */
  load() {
    const generation = ++this.generation;
    this.#reset();
    this.loadPromise = this.#load(generation);
    return this.loadPromise;
  }

  async fetchMinute(minute, snapshotId) {
    const generation = this.generation;
    const rows = [];
    const params = {
      from_ms: minute * MINUTE_MS,
      to_ms: (minute + 1) * MINUTE_MS,
      include_buckets: false,
      limit: 2000,
    };
    if (snapshotId !== undefined) {
      params.snapshot_id = snapshotId;
    }
    do {
      const data = await this.request(params);
      if (this.destroyed || generation !== this.generation) {
        return [];
      }
      params.snapshot_id = data.snapshot_id;
      rows.push(...data.danmaku);
      if (!data.next_cursor) {
        break;
      }
      params.after_ms = data.next_cursor.at_ms;
      params.after_id = data.next_cursor.id;
    } while (true);
    return rows;
  }

  async createSnapshot() {
    const data = await this.request({ metadata_only: true });
    return new DanmakuSnapshot(data, (minute, id) =>
      this.fetchMinute(minute, id)
    );
  }

  // 区间左闭右开 [fromMs, toMs)。播放时每 tick 都会调，没弹幕的分钟不发请求。
  async ensureRange(fromMs, toMs) {
    await this.loadPromise;
    const first = Math.max(0, Math.floor(fromMs / MINUTE_MS));
    const last = Math.max(first, Math.floor((toMs - 1) / MINUTE_MS));
    await Promise.all(
      Array.from({ length: last - first + 1 }, (_, i) =>
        this.ensureMinute(first + i)
      )
    );
  }

  async ensureMinute(minute) {
    if (
      this.destroyed ||
      !this.bucketCounts ||
      this.loadedMinutes.has(minute)
    ) {
      return;
    }
    if (!this.bucketCounts.has(minute)) {
      this.loadedMinutes.add(minute);
      return;
    }
    if (this.loadingMinutes.has(minute)) {
      return this.loadingMinutes.get(minute);
    }
    const generation = this.generation;
    const task = this.fetchMinute(minute).then((rows) => {
      if (this.destroyed || generation !== this.generation) {
        return;
      }
      rows.forEach((row) => insertRow(this.rows, row));
      this.loadedMinutes.add(minute);
      this.#emit();
    });
    this.loadingMinutes.set(minute, task);
    try {
      await task;
    } finally {
      if (generation === this.generation) {
        this.loadingMinutes.delete(minute);
      }
    }
  }

  /**
   * @param {{body:string, atMs:number, style:string, color:string}} draft
   * @returns {Promise<object|null>} 成功返回新行，失败返回 null（错误已弹窗）
   */
  async create({ body, atMs, style, color }) {
    try {
      const result = await ajax(`${this.url}.json`, {
        type: "POST",
        data: { body, at_ms: atMs, style, color },
      });
      return result.danmaku || null;
    } catch (error) {
      popupAjaxError(error);
      return null;
    }
  }

  /**
   * 发一条弹幕：三个页面都走这一个方法。
   *
   * 流程固定成一条线，避免同一条从多处上屏：
   *   1. 先乐观画到画面（用临时身份 optimistic-<n>），用户立刻看到自己发的；
   *   2. 服务器回来拿到真 id：把画面那条的身份换成 row-<id>，**不重画**；
   *   3. 只把它插进列表，不走 onAppend（那条路是给「别人发的」用的）。
   *
   * @param {{body:string, atMs:number, style:string, color:string}} draft
   * @param {{layer:object}} options 画到哪一层
   * @returns {Promise<object|null>} 成功返回服务器行
   */
  async send({ body, atMs, style, color }, { layer = null } = {}) {
    const text = String(body || "").trim();
    if (!text) {
      return null;
    }

    const optimisticKey = "optimistic-" + ++this.optimisticSeq;
    layer?.shoot?.(
      { body: text, at_ms: atMs, style, color },
      { force: true, key: optimisticKey }
    );

    const row = await this.create({ body: text, atMs, style, color });
    if (!row) {
      layer?.drop?.(optimisticKey);
      return null;
    }
    if (row.pending_review) {
      // 进审核队列的不会出现在列表里，画面那条也不留
      layer?.drop?.(optimisticKey);
      return row;
    }
    // 先换身份再进列表：换完之后这条在层里就是 row-<id>，
    // 列表重建触发的队列重放会认出来，不会再画一遍。
    layer?.adoptId?.(optimisticKey, row.id);
    this.acceptOwn(row);
    return row;
  }

  /**
   * 自己刚发出去的那条，服务器已确认。
   *
   * 画面早就画过了（乐观绘制），所以这里**只进列表、不再回调 onAppend**，
   * 否则同一条会画第二遍。别人发的走 #receive，那条才需要上屏。
   *
   * @param {object} row 服务器返回的完整行
   */
  acceptOwn(row) {
    if (this.destroyed || !row?.id) {
      return;
    }
    if (!insertRow(this.rows, row)) {
      this.#emit();
      return;
    }
    const minute = Math.floor((Number(row.at_ms) || 0) / MINUTE_MS);
    this.bucketCounts?.set(minute, (this.bucketCounts.get(minute) || 0) + 1);
    // 列表用它判断「有新弹幕」；不调用 onAppend，避免画面再画一遍。
    this.listeners.forEach((listener) => listener(row));
    this.snapshotId = Math.max(this.snapshotId, row.id);
    this.#emit();
  }

  async flag(row, reason) {
    if (!row) {
      return false;
    }
    try {
      await ajax(`${this.url}/${row.id}/flag`, {
        type: "POST",
        data: { reason: reason || "" },
      });
      return true;
    } catch (error) {
      popupAjaxError(error);
      return false;
    }
  }

  async remove(row) {
    if (!row) {
      return false;
    }
    try {
      await ajax(`${this.url}/${row.id}`, { type: "DELETE" });
      this.rows = this.rows.filter((item) => item.id !== row.id);
      const minute = Math.floor((Number(row.at_ms) || 0) / MINUTE_MS);
      const count = this.bucketCounts?.get(minute) || 0;
      if (count > 1) {
        this.bucketCounts.set(minute, count - 1);
      } else {
        this.bucketCounts?.delete(minute);
      }
      this.#emit();
      return true;
    } catch (error) {
      popupAjaxError(error);
      return false;
    }
  }

  destroy() {
    this.destroyed = true;
    this.generation++;
    this.listeners.clear();
    if (this.messageBus) {
      this.messageBus.unsubscribe(this.channel, this.onMessage);
      this.messageBus.unsubscribe(this.syncChannel, this.onSyncMessage);
      this.messageBus = null;
    }
    this.onChange = null;
    this.onAppend = null;
    this.optimisticSeq = 0;
    this.rows = [];
  }

  async #load(generation) {
    const data = await this.request({ limit: INITIAL_LIMIT });
    if (this.destroyed || generation !== this.generation) {
      return;
    }
    this.canSend = !!data.can_send;
    this.canColor = !!data.can_color;
    this.palette = this.canColor && data.colors ? data.colors : ["#ffffff"];
    this.maxLength = data.max_length || 100;
    this.snapshotId = data.snapshot_id || 0;
    this.bucketCounts = new Map(
      (data.buckets || []).map((b) => [b.minute, b.count])
    );
    (data.danmaku || []).forEach((row) => insertRow(this.rows, row));
    // 导入量超过首屏 2000 条时，手动刚发的那条可能不在第一页；
    // 服务端单独带回本人最近的弹幕，刷新后仍然能上屏。
    (data.mine || []).forEach((row) => insertRow(this.rows, row));

    const cursorMinute = data.next_cursor
      ? Math.floor(data.next_cursor.at_ms / MINUTE_MS)
      : Infinity;
    for (const minute of this.bucketCounts.keys()) {
      if (minute < cursorMinute) {
        this.loadedMinutes.add(minute);
      }
    }
    this.complete = !data.next_cursor;
    this.#emit();
  }

  #reset() {
    this.rows = [];
    this.loadedMinutes.clear();
    this.loadingMinutes.clear();
    this.bucketCounts = null;
    this.complete = false;
    this.loadPromise = null;
  }

  #receive(row) {
    if (this.destroyed || !row?.id || !insertRow(this.rows, row)) {
      return;
    }
    const minute = Math.floor((Number(row.at_ms) || 0) / MINUTE_MS);
    this.bucketCounts?.set(minute, (this.bucketCounts.get(minute) || 0) + 1);
    this.listeners.forEach((listener) => listener(row));
    this.onAppend?.(row);
    this.#emit();
  }

  #emit() {
    this.onChange?.([...this.rows]);
  }
}

export { TICK_MS };
