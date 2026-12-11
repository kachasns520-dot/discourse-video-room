/**
 * 弹幕层（canvas 版，照 LightSNS）。
 *
 * 绘制一律是 LightSNS 那一套：一张 canvas 铺满画面，弹幕是普通 JS 对象，
 * 每帧清屏重画，位置自己算。DOM 里只有一个 canvas（跨域源再加一层命中格）。
 *
 * 点击照 LightSNS：canvas 不吃鼠标，鼠标监听挂在画面那一格上，
 * 用坐标反查命中哪条；命中的冻结并高亮，这时点击才被接管。
 * 跨域 iframe（YouTube / B 站）收不到父页鼠标事件，构造时传 interactive:false
 * 就整套不挂——那两种源的操作走弹幕列表。
 *
 * 对外契约没变：tick / setQueue / setOptions / shoot / clear / destroy。
 */

const LINE_HEIGHT_RATIO = 1.4;
const BASE_FONT_SIZE = 20;
const DURATION_SEC = 8;
const TOP_DURATION_SEC = 3;
const SEEK_TOLERANCE_MS = 500;
// 往前跳时往回补的窗口：够装下起播那一段，又不会把几分钟的积压一次吐光
const JUMP_BACKFILL_MS = 3000;
// 外面 100ms 才 tick 一次；超过这个时间没 tick 就当成停了
const PLAYING_WINDOW_MS = 600;
// 同时挂在画面上的上限。超过这个数的老的一条直接被新的一条顶掉：
// 一条弹幕 8 秒，正常视频同时挂 20~40 条；500 条只在「几秒钟涌进几百条」
// 那种极端情况下才会达到，那时人也看不清，不如保住帧率。
const MAX_ACTIVE = 120;

export default class DanmakuLayer {
  // neverDrop: 沉浸式用。轨道占满时不再丢弃，而是挑最早空出来的那条复用（允许重叠）。
  constructor(element, { interactive = true, neverDrop = false } = {}) {
    this.element = element;
    this.neverDrop = neverDrop;
    this.host = element?.parentElement || element;
    this.interactive = interactive;

    this.options = { opacity: 1, speed: 1, area: 1, visible: true };
    this.queue = [];
    this.cursor = 0;
    this.lastMs = null;
    this.lastTickAt = 0;
    this.active = [];
    // 本轮流（从上一次跳转算起）已经放到画面上的 row id：
    // 队列重建、实时回执、乐观绘制都拿它当「这条我已经画过」的依据。
    this.fired = new Set();
    this.tracks = [];
    this.nextId = 1;
    this.hoverBullet = null;

    this.canvas = null;
    this.ctx = null;
    // 静止状态下画面是不是已经清干净了（静止时整帧跳过，靠这个标志收尾）
    this._cleared = false;
    this.dpr = window.devicePixelRatio || 1;
    this.trackHeight = BASE_FONT_SIZE * LINE_HEIGHT_RATIO;

    this._build();
    this._bind();
    this._startLoop();
  }

  get width() {
    return this.element?.clientWidth || 0;
  }

  get height() {
    return this.element?.clientHeight || 0;
  }

  resize() {
    if (!this.canvas || !this.ctx) {
      return 0;
    }
    const w = this.width;
    const h = this.height;
    if (!w || !h) {
      return 0;
    }
    this.dpr = window.devicePixelRatio || 1;
    this.canvas.width = Math.round(w * this.dpr);
    this.canvas.height = Math.round(h * this.dpr);
    this.canvas.style.width = w + "px";
    this.canvas.style.height = h + "px";
    this.ctx.setTransform(this.dpr, 0, 0, this.dpr, 0, 0);

    const areaHeight = Math.max(this.trackHeight, h * this.options.area);
    const count = Math.max(1, Math.floor(areaHeight / this.trackHeight));
    this.tracks.length = count;
    for (let i = 0; i < count; i++) {
      if (this.tracks[i] === undefined) {
        this.tracks[i] = 0;
      }
    }
    return count;
  }

  // 对外选项
  setOptions(patch) {
    Object.assign(this.options, patch || {});
    if (!this.options.visible) {
      this.clear();
    }
    this.resize();
    this._render();
  }

  setQueue(rows) {
    this.queue = (rows || [])
      .filter((row) => row && row.body)
      .map((row) => ({ row, atMs: Number(row.at_ms) || 0 }))
      .sort((a, b) => a.atMs - b.atMs);
    // 列表是异步到的：这时 lastMs 可能已经是 0（第一帧就置过），
    // 直接找「大于 0」的会把 at_ms=0 的整批跳掉。留一格容差。
    this.cursor = this._firstAfter((this.lastMs ?? 0) - SEEK_TOLERANCE_MS);
  }

  /** 外面每 100ms 交一次视频时间 */
  tick(ms) {
    this.lastTickAt = performance.now();

    if (!this.options.visible) {
      return;
    }
    if (this.height !== this._lastHeight) {
      this._lastHeight = this.height;
      this.resize();
    }
    if (this.lastMs === null) {
      this.lastMs = ms;
      return;
    }

    const delta = ms - this.lastMs;
    this.lastMs = ms;

    if (delta < -SEEK_TOLERANCE_MS) {
      this.clear();
      this.cursor = this._firstAfter(ms - SEEK_TOLERANCE_MS);
      return;
    }

    if (delta > 2000) {
      this.clear();
      this.cursor = this._firstAtOrAfter(ms - JUMP_BACKFILL_MS);
      return;
    }

    while (
      this.cursor < this.queue.length &&
      this.queue[this.cursor].atMs <= ms
    ) {
      const row = this.queue[this.cursor].row;
      this.cursor++;
      // 同一条在本轮流里已经上过屏：队列被重建（每来一条新弹幕都会重建一次）
      // 会让游标回退，这里靠 id 认出来，不再画第二遍。
      if (row?.id && this.fired.has(row.id)) {
        continue;
      }
      if (!this.shoot(row, { force: false })) {
        continue;
      }
      if (row?.id) {
        this.fired.add(row.id);
      }
    }
  }

  /**
   * 放一条。force = true 是用户自己刚发的：没有空轨也要挤一条进去。
   */
  shoot(row, { force = false, key = null } = {}) {
    if (!this.ctx || !row || !row.body || !this.options.visible) {
      return null;
    }

    // 身份：有 row.id 就用它，没有（自己刚发、服务器还没回）就用调用方给的临时键。
    // 同一条已经在画面上就不再画第二遍 —— 不论是 queue 重放、实时回执还是乐观绘制。
    const identity = row.id ? "row-" + row.id : key || null;
    // 本轮流已经上过屏 / 此刻正挂在画面上，都不再画第二遍。
    if (row?.id) {
      if (this.fired.has(row.id)) {
        return identity;
      }
      this.fired.add(row.id);
    }
    if (
      identity &&
      this.active.some((bullet) => bullet.identity === identity)
    ) {
      return identity;
    }

    const style = row.style || "scroll";
    const text = String(row.body);
    const fontSize = this._fontSize();
    const ctx = this.ctx;
    ctx.save();
    ctx.font = this._font(style, fontSize);
    const textWidth = ctx.measureText(text).width;
    ctx.restore();

    const duration =
      style === "scroll"
        ? DURATION_SEC / Math.max(0.25, this.options.speed)
        : TOP_DURATION_SEC;

    const speedPx =
      style === "scroll" ? (this.width + textWidth) / duration : 0;
    const holdMs =
      style === "scroll"
        ? Math.ceil(((textWidth + 24) / Math.max(1, speedPx)) * 1000)
        : TOP_DURATION_SEC * 1000;

    let track = this._acquire(now(), holdMs);
    if (track === -1) {
      if (!force) {
        return null;
      }
      track = 0;
    }

    const bullet = {
      key: identity || "dm-" + this.nextId++,
      identity,
      data: row,
      text,
      style,
      color: row.color || "#ffffff",
      fontSize,
      textWidth,
      track,
      x:
        style === "scroll"
          ? this.width
          : Math.max(0, (this.width - textWidth) / 2),
      speed: speedPx,
      life: 0,
      maxLife: duration,
      alpha: 1,
      frozen: false,
    };

    // 上限：极端情况下（几秒内涌进几百条）只保留最新的这些。
    // 超出就从头丢，丢掉的这条已经不可见了 —— 画面本来就看不清。
    if (this.active.length >= MAX_ACTIVE) {
      this.active.splice(0, this.active.length - MAX_ACTIVE + 1);
    }
    this.active.push(bullet);
    this._cleared = false;
    this._render();
    return bullet.identity;
  }

  /**
   * 乐观绘制的那条拿到真实 id 后换身份。
   * 不重画、不重排队：画面上就是同一条，只是从临时键换成 row-<id>，
   * 这样之后队列重放 / 实时回执再送来同一条时能被认出来。
   */
  /** 乐观绘制失败（服务器拒了 / 进审核）：把那条从画面上撤掉。 */
  drop(key) {
    if (!key) {
      return;
    }
    const index = this.active.findIndex((bullet) => bullet.identity === key);
    if (index !== -1) {
      this.active.splice(index, 1);
      this._render();
    }
  }

  adoptId(fromKey, rowId) {
    if (!fromKey || !rowId) {
      return;
    }
    const toKey = "row-" + rowId;
    // 竞态：回落的数据可能比这条回执先到，队列已经把同一条画上去了。
    // 那种情况下留着队列那份、撤掉乐观那份，画面上始终只有一条。
    const alreadyDrawn = this.active.some(
      (bullet) => bullet.identity === toKey
    );
    for (let i = this.active.length - 1; i >= 0; i--) {
      const bullet = this.active[i];
      if (bullet.identity !== fromKey) {
        continue;
      }
      if (alreadyDrawn) {
        this.active.splice(i, 1);
      } else {
        bullet.identity = toKey;
        bullet.key = toKey;
      }
    }
    this.fired.add(rowId);
    this._render();
  }

  // 清理
  clear() {
    this.active.length = 0;
    this.fired.clear();
    // 只重置占用时间，不能把轨道数组清空：
    // 清空后 _acquire 会以「没有轨道」为由把之后每一条都丢掉。
    for (let i = 0; i < this.tracks.length; i++) {
      this.tracks[i] = 0;
    }
    this.hoverBullet = null;
    this._cleared = false;
    this._render();
  }

  destroy() {
    if (this._raf) {
      cancelAnimationFrame(this._raf);
      this._raf = null;
    }
    this._unbind();
    this.clear();
    this.queue = [];
    this.canvas?.parentElement?.removeChild(this.canvas);
    this.canvas = null;
    this.ctx = null;
    this.element = null;
    this.host = null;
  }

  // 构建
  _build() {
    if (!this.element) {
      return;
    }
    const canvas = document.createElement("canvas");
    canvas.className = "danmaku-canvas";
    canvas.setAttribute("aria-hidden", "true");
    this.element.appendChild(canvas);
    this.canvas = canvas;
    this.ctx = canvas.getContext("2d");

    this.resize();
  }

  _firstAfter(ms) {
    const index = this.queue.findIndex((item) => item.atMs > ms);
    return index === -1 ? this.queue.length : index;
  }

  _firstAtOrAfter(ms) {
    const index = this.queue.findIndex((item) => item.atMs >= ms);
    return index === -1 ? this.queue.length : index;
  }

  // 轨道
  _fontSize() {
    const scale = Math.min(1, Math.max(0.72, this.width / 900));
    return Math.round(BASE_FONT_SIZE * scale);
  }

  _font(style, fontSize) {
    const bold = style === "top" || style === "bottom" ? "700 " : "";
    return (
      bold +
      fontSize +
      'px "PingFang SC", "Microsoft YaHei", system-ui, sans-serif'
    );
  }

  _paddingTop() {
    return Math.round(this.trackHeight * 0.4);
  }

  _paddingBottom() {
    return Math.round(this.trackHeight * 0.5);
  }

  _acquire(nowMs, holdMs) {
    const count = this.tracks.length;
    if (!count) {
      return -1;
    }
    for (let i = 0; i < count; i++) {
      if (!this.tracks[i] || this.tracks[i] <= nowMs) {
        this.tracks[i] = nowMs + holdMs;
        return i;
      }
    }

    // 全满：默认返回 -1（这条不画）。沉浸式传了 neverDrop，
    // 就挑最早空出来的那条复用 —— 宁可两条叠一下，也不让弹幕凭空消失。
    if (this.neverDrop) {
      let earliest = 0;
      for (let i = 1; i < count; i++) {
        if (this.tracks[i] < this.tracks[earliest]) {
          earliest = i;
        }
      }
      this.tracks[earliest] = nowMs + holdMs;
      return earliest;
    }

    return -1;
  }

  /** 三种形态各自算 y：滚动与顶部从上往下排，底部从下往上 */
  _yOf(bullet) {
    const top =
      bullet.track * this.trackHeight +
      this.trackHeight * 0.5 +
      this._paddingTop();
    if (bullet.style !== "bottom") {
      return top;
    }
    const areaHeight = this.height * this.options.area;
    return (
      areaHeight -
      this._paddingBottom() -
      bullet.track * this.trackHeight -
      this.trackHeight * 0.5
    );
  }

  // 绘制
  /**
   * 绘制循环。
   *
   * 只在「有东西要动」的时候画：
   *   - 没有活动弹幕 → 不画（视频暂停 / 弹幕关掉 / 这一段没弹幕时完全不占 GPU）
   *   - 页面在后台 → 不画（切回来的第一帧会自动恢复）
   * 这样静止状态下这一层是 0 draw call，不会跟视频本身的解码抢帧。
   */
  _startLoop() {
    if (this._raf) {
      return;
    }
    let last = performance.now();
    const loop = () => {
      const nowMs = performance.now();
      let dt = (nowMs - last) / 1000;
      last = nowMs;
      // 切后台回来会有一大跳，压住，不然弹幕瞬间飞过去
      if (dt > 0.05) {
        dt = 0.016;
      }
      const playing = nowMs - this.lastTickAt < PLAYING_WINDOW_MS;
      if (playing) {
        this._advance(dt);
      }
      // 静止（没弹幕 / 暂停 / 关掉）时整帧跳过，连清屏都省了
      if (this.active.length) {
        this._render();
      } else if (!this._cleared) {
        // 画面上最后一条刚消失：补一次清屏再进入静止
        this._render();
        this._cleared = true;
      }
      this._raf = requestAnimationFrame(loop);
    };
    this._raf = requestAnimationFrame(loop);
  }

  _advance(dt) {
    const active = this.active;
    for (let i = active.length - 1; i >= 0; i--) {
      const b = active[i];
      if (b.frozen) {
        continue;
      }
      b.life += dt;
      if (b.life >= b.maxLife) {
        active.splice(i, 1);
        continue;
      }
      if (b.style === "scroll") {
        b.x -= b.speed * dt;
      } else if (b.maxLife - b.life < 0.3) {
        b.alpha = Math.max(0, (b.maxLife - b.life) / 0.3);
      }
    }
  }

  _render() {
    const ctx = this.ctx;
    if (!ctx) {
      return;
    }
    const w = this.width;
    const h = this.height;
    ctx.setTransform(this.dpr, 0, 0, this.dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);

    if (!this.options.visible || !this.active.length) {
      this._cleared = true;
      return;
    }
    this._cleared = false;

    ctx.textBaseline = "middle";
    ctx.lineJoin = "round";
    ctx.lineWidth = 2;

    for (let i = 0; i < this.active.length; i++) {
      const b = this.active[i];
      const y = this._yOf(b);
      ctx.save();
      ctx.globalAlpha = this.options.opacity * b.alpha;

      if (b === this.hoverBullet) {
        const pad = 5;
        const bx = b.x - pad;
        const by = y - b.fontSize * 0.72;
        const bw = b.textWidth + pad * 2;
        const bh = b.fontSize * 1.44;
        const r = 4;
        ctx.fillStyle = "rgba(0, 0, 0, 0.55)";
        ctx.beginPath();
        ctx.moveTo(bx + r, by);
        ctx.lineTo(bx + bw - r, by);
        ctx.quadraticCurveTo(bx + bw, by, bx + bw, by + r);
        ctx.lineTo(bx + bw, by + bh - r);
        ctx.quadraticCurveTo(bx + bw, by + bh, bx + bw - r, by + bh);
        ctx.lineTo(bx + r, by + bh);
        ctx.quadraticCurveTo(bx, by + bh, bx, by + bh - r);
        ctx.lineTo(bx, by + r);
        ctx.quadraticCurveTo(bx, by, bx + r, by);
        ctx.closePath();
        ctx.fill();
      }

      ctx.font = this._font(b.style, b.fontSize);
      ctx.strokeStyle = "rgba(0, 0, 0, 0.65)";
      ctx.strokeText(b.text, b.x, y);
      ctx.fillStyle = b.color;
      ctx.fillText(b.text, b.x, y);
      ctx.restore();
    }
  }

  // 鼠标：host 模式（照 LightSNS，同源视频用）
  _bind() {
    if (!this.interactive || !this.host) {
      return;
    }
    this._onMove = (event) => {
      const hit = this._hitTest(event.clientX, event.clientY);
      if (hit === this.hoverBullet) {
        return;
      }
      if (this.hoverBullet) {
        this.hoverBullet.frozen = false;
      }
      this.hoverBullet = hit;
      if (hit) {
        hit.frozen = true;
      }
      this.host.style.cursor = hit ? "pointer" : "";
      this._render();
    };

    this._onLeave = () => {
      if (this.hoverBullet) {
        this.hoverBullet.frozen = false;
        this.hoverBullet = null;
      }
      this.host.style.cursor = "";
      this._render();
    };

    // 只有鼠标正停在弹幕上才接管，否则照常交给播放器
    this._onClick = (event) => {
      if (!this.hoverBullet || !this.onItemClick) {
        return;
      }
      event.stopPropagation();
      event.preventDefault();
      this.onItemClick(this.hoverBullet.data, event);
    };

    this.host.addEventListener("mousemove", this._onMove);
    this.host.addEventListener("mouseleave", this._onLeave);
    this.host.addEventListener("click", this._onClick, true);
  }

  _unbind() {
    if (!this.host || !this._onMove) {
      return;
    }
    this.host.removeEventListener("mousemove", this._onMove);
    this.host.removeEventListener("mouseleave", this._onLeave);
    this.host.removeEventListener("click", this._onClick, true);
    this._onMove = null;
  }

  _hitTest(clientX, clientY) {
    if (!this.canvas || !this.active.length) {
      return null;
    }
    const rect = this.canvas.getBoundingClientRect();
    const x = clientX - rect.left;
    const y = clientY - rect.top;
    for (let i = this.active.length - 1; i >= 0; i--) {
      const b = this.active[i];
      const by = this._yOf(b);
      const half = b.fontSize * 0.72;
      if (
        x >= b.x - 4 &&
        x <= b.x + b.textWidth + 4 &&
        y >= by - half &&
        y <= by + half
      ) {
        return b;
      }
    }
    return null;
  }
}

function now() {
  return performance.now();
}
