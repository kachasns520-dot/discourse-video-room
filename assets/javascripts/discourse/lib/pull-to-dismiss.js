/**
 * 底部抽屉的下拉关闭手势（modifier）。
 *
 * 只做一件事：把「什么时候该关」判准。上一版只看「向下位移 > 80」，
 * 于是在列表里往上翻一点、或者斜着滑一下就把整块面板关掉（用户报的误触）。
 *
 * 现在的判据：
 *   1. 抽屉里的滚动容器严格在顶部（scrollTop <= 1）才接管 —— 列表已经滚下去时，
 *      往下滑是翻列表，不是关面板；
 *   2. 位移必须是纯垂直向下（|dy| > |dx| * 1.5）—— 斜滑是横向手势，不接管；
 *   3. 方向确认前先攒够 8px，不把点击时的手指抖动当拖动。
 *
 * 松手：位移 > 120px，或最近 120ms 的速度 > 0.75px/ms（快速甩动）才关；
 * 否则把位移归零，由 CSS 的 transform 过渡平滑弹回去。
 *
 * 用 modifier 而不是 `{{on "touchmove"}}`：Ember 的 on 修饰符挂的是 passive
 * 监听，preventDefault 无效，真机上这段拖动会被浏览器当成页面滚动抢走，
 * 面板就不跟手了。
 */

export const CLOSE_DISTANCE = 120;
export const CLOSE_VELOCITY = 0.75;
export const VERTICAL_RATIO = 1.5;
const DIRECTION_SLOP = 8;
const VELOCITY_WINDOW_MS = 120;

export function createPullToDismiss({ onOffset, onClose, scrollerSelector }) {
  let startX = null;
  let startY = null;
  let lastY = null;
  let lastAt = 0;
  let velocity = 0;
  let axis = null;
  let dragging = false;
  let element = null;
  // 当前跟手位移。onEnd 里要读它算阈值，所以放在闭包里而不是 state 里。
  let currentOffset = 0;

  const scroller = () =>
    (scrollerSelector && element?.querySelector(scrollerSelector)) || element;

  // 滚不到 1px 以内才算顶部：面板自己有 padding，容差给 1px。
  const atTop = () => {
    const node = scroller();
    return !node || node.scrollTop <= 1;
  };

  const reset = () => {
    startX = null;
    startY = null;
    lastY = null;
    lastAt = 0;
    velocity = 0;
    axis = null;
    dragging = false;
  };

  const block = (event) => {
    if (event.cancelable) {
      event.preventDefault();
    }
    // 让上层（沉浸页的整屏滚动）知道这一段手势被面板吃掉了
    event.stopPropagation?.();
  };

  const onStart = (event) => {
    reset();
    const touch = event.touches?.[0];
    if (!touch) {
      return;
    }
    // 不在顶部就从一开始不接管：这一次手势是给列表的
    if (!atTop()) {
      return;
    }
    startX = touch.clientX;
    startY = touch.clientY;
    lastY = touch.clientY;
    lastAt = event.timeStamp || performance.now();
  };

  const onMove = (event) => {
    if (startY == null) {
      return;
    }
    const touch = event.touches?.[0];
    if (!touch) {
      return;
    }

    const dy = touch.clientY - startY;
    const dx = touch.clientX - startX;

    // 已经跟手之后列表被顶上去了：立刻让出去，别跟列表抢
    if (dragging && !atTop()) {
      reset();
      offset(0);
      return;
    }

    if (axis === null) {
      if (Math.abs(dy) < DIRECTION_SLOP && Math.abs(dx) < DIRECTION_SLOP) {
        return;
      }
      // 纯垂直向下才接管；横向、斜向、向上都不接管
      if (dy <= 0 || Math.abs(dy) <= Math.abs(dx) * VERTICAL_RATIO) {
        axis = "x";
        return;
      }
      axis = "y";
      dragging = true;
      block(event);
    }

    if (axis !== "y") {
      return;
    }

    const now = event.timeStamp || performance.now();
    const dt = now - lastAt;
    if (dt > 0) {
      velocity = (touch.clientY - lastY) / dt;
      lastY = touch.clientY;
      lastAt = now;
    }

    // 上限到面板自身高度：再多也没有意义，也免得把面板拖出屏外
    const limit = element?.offsetHeight || dy;
    offset(Math.max(0, Math.min(dy, limit)));
    block(event);
  };

  const onEnd = (event) => {
    if (!dragging) {
      reset();
      return;
    }
    const stale = (event.timeStamp || performance.now()) - lastAt;
    const speed = stale > VELOCITY_WINDOW_MS ? 0 : velocity;
    const distance = currentOffset;

    reset();
    // 归零后由 CSS transition 把面板平滑送回原位（未达阈值时的回弹）
    offset(0);

    if (distance > CLOSE_DISTANCE || speed > CLOSE_VELOCITY) {
      onClose?.();
    }
  };

  const offset = (value) => {
    currentOffset = value;
    onOffset(value);
  };

  return {
    mount(node) {
      element = node;
      node.addEventListener("touchstart", onStart, { passive: true });
      node.addEventListener("touchmove", onMove, { passive: false });
      node.addEventListener("touchend", onEnd, { passive: true });
      node.addEventListener("touchcancel", onEnd, { passive: true });

      return () => {
        node.removeEventListener("touchstart", onStart);
        node.removeEventListener("touchmove", onMove);
        node.removeEventListener("touchend", onEnd);
        node.removeEventListener("touchcancel", onEnd);
        element = null;
        reset();
      };
    },
  };
}
