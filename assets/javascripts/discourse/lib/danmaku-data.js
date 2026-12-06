export const MINUTE_MS = 60000;
export const ROW_HEIGHT = 40;

export function compareRows(a, b) {
  return a.at_ms - b.at_ms || a.id - b.id;
}

// 数组已排序；相同毫秒以 id 稳定排序，不对整段重新 sort。
export function insertRow(rows, row) {
  let lo = 0;
  let hi = rows.length;
  while (lo < hi) {
    const mid = Math.floor((lo + hi) / 2);
    if (compareRows(rows[mid], row) < 0) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  if (rows[lo]?.id === row.id) {
    return false;
  }
  rows.splice(lo, 0, row);
  return true;
}

// 元数据只保存有弹幕的分钟。未加载的分钟用计数占位，不创建全部行对象。
export class DanmakuSnapshot {
  /**
   * 用已经在内存里的整段弹幕建快照：不发请求，打开列表即可显示。
   * rows 必须按 compareRows 排好序（session 一直维持这个顺序）。
   */
  static fromRows(rows, id) {
    const counts = new Map();
    const byMinute = new Map();
    for (const row of rows) {
      const minute = Math.floor(row.at_ms / MINUTE_MS);
      counts.set(minute, (counts.get(minute) || 0) + 1);
      if (!byMinute.has(minute)) {
        byMinute.set(minute, []);
      }
      byMinute.get(minute).push(row);
    }
    const buckets = [...counts].map(([minute, count]) => ({ minute, count }));
    const snapshot = new DanmakuSnapshot({ snapshot_id: id, buckets }, () =>
      Promise.resolve([])
    );
    byMinute.forEach((list, minute) => snapshot.loaded.set(minute, list));
    return snapshot;
  }

  constructor(data, request) {
    this.id = data.snapshot_id;
    this.request = request;
    this.buckets = [];
    this.total = 0;
    this.loaded = new Map();
    this.loading = new Map();
    for (const bucket of data.buckets || []) {
      this.buckets.push({ ...bucket, start: this.total });
      this.total += bucket.count;
    }
  }

  bucketAt(index) {
    let lo = 0;
    let hi = this.buckets.length;
    while (lo < hi) {
      const mid = Math.floor((lo + hi) / 2);
      if (this.buckets[mid].start + this.buckets[mid].count <= index) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return this.buckets[lo];
  }

  indexAt(ms) {
    const minute = Math.floor(ms / MINUTE_MS);
    const bucket = this.buckets.find((b) => b.minute >= minute);
    if (!bucket) {
      return Math.max(0, this.total - 1);
    }
    const rows = this.loaded.get(bucket.minute);
    const offset = rows?.findIndex((r) => r.at_ms >= ms) ?? 0;
    return bucket.start + Math.max(0, offset);
  }

  rowAt(index) {
    const b = this.bucketAt(index);
    return b && this.loaded.get(b.minute)?.[index - b.start];
  }

  async ensureMinute(minute) {
    if (this.loaded.has(minute)) {
      return;
    }
    if (this.loading.has(minute)) {
      return this.loading.get(minute);
    }
    const task = this.request(minute, this.id).then((rows) =>
      this.loaded.set(minute, rows)
    );
    this.loading.set(minute, task);
    try {
      await task;
    } finally {
      this.loading.delete(minute);
    }
  }

  async ensureWindow(start, end) {
    const buckets = this.buckets.filter(
      (b) => b.start < end && b.start + b.count > start
    );
    await Promise.all(buckets.map((b) => this.ensureMinute(b.minute)));
  }
}
