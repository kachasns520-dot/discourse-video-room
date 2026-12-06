/**
 * 弹幕轨道分配。
 *
 * 只做一件事：给一条弹幕找一个不会压到前一条的轨道。
 * 轨道高度固定，轨道数由可用高度算出来；没有空轨就返回 -1，由调用方决定丢弃还是等。
 */
export default class DanmakuTracker {
  constructor(trackHeight) {
    this.trackHeight = trackHeight;
    // 每条轨道记录“下一条最早可以进的时间”，单位毫秒（performance.now）
    this.freeAt = [];
  }

  /** 可用高度变了就重算轨道数，已经占用的轨道保持原样。 */
  resize(availableHeight) {
    const count = Math.max(1, Math.floor(availableHeight / this.trackHeight));
    this.freeAt.length = count;
    return count;
  }

  /**
   * 申请一条轨道。
   * @param {number} now 当前时间（performance.now）
   * @param {number} holdMs 这条弹幕占住这条轨道多久
   * @returns {number} 轨道序号，-1 表示没有空轨
   */
  acquire(now, holdMs) {
    for (let i = 0; i < this.freeAt.length; i++) {
      if (!this.freeAt[i] || this.freeAt[i] <= now) {
        this.freeAt[i] = now + holdMs;
        return i;
      }
    }
    return -1;
  }

  reset() {
    this.freeAt.length = 0;
  }
}
