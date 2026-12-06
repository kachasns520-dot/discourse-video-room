/**
 * YouTube 跨域 iframe 里读不到 videoWidth / videoHeight，官方 IFrame API
 * 也没有尺寸接口。这里用 YouTube 的「原始比例缩略图」oar2.jpg 反推画面比例：
 *
 *   - oar2 是未裁剪的原始比例图，横屏实测 1920×1080、竖屏实测 1080×1440；
 *   - i.ytimg.com 允许跨域（Access-Control-Allow-Origin: *），
 *     而且 <img> 的 naturalWidth / naturalHeight 本来就不受跨域限制；
 *   - maxresdefault / hqdefault 永远是 16:9 / 4:3（竖屏会补黑边），
 *     不能拿来判方向，这里不用它们。
 *
 * oar2 属于 YouTube 未公开承诺的图片变体：取不到时要安静地回落默认 16:9，
 * 绝不能让弹幕层或播放器卡住。结果按 videoId 缓存在 localStorage，
 * 同一个视频只探测一次。
 */

export const DEFAULT_ASPECT = "16 / 9";

const CACHE_PREFIX = "video-room:yt-aspect:";
const PROBE_TIMEOUT_MS = 4000;

/** "1280 / 720" → 1.7778；解析不了给 16:9。 */
export function ratioOf(aspect) {
  const match = String(aspect || "").match(
    /(\d+(?:\.\d+)?)\s*\/\s*(\d+(?:\.\d+)?)/
  );
  if (!match) {
    return 16 / 9;
  }
  const ratio = Number(match[1]) / Number(match[2]);
  return Number.isFinite(ratio) && ratio > 0.2 && ratio < 5 ? ratio : 16 / 9;
}

/** 像素尺寸 → "w / h"。比例离谱（不是画面）时返回 null。 */
export function aspectFromSize(width, height) {
  if (!(width > 0) || !(height > 0)) {
    return null;
  }
  const ratio = width / height;
  if (ratio < 0.2 || ratio > 5) {
    return null;
  }
  return `${Math.round(width)} / ${Math.round(height)}`;
}

function safeStore(store) {
  return {
    get(key) {
      try {
        return store?.getItem(key) || null;
      } catch {
        return null;
      }
    },
    set(key, value) {
      try {
        store?.setItem(key, value);
      } catch {
        // 无痕模式 / 配额满：缓存失败不影响功能
      }
    },
  };
}

function probeThumbnail(url, timeoutMs) {
  return new Promise((resolve) => {
    if (typeof Image === "undefined") {
      resolve(null);
      return;
    }
    const image = new Image();
    let settled = false;
    const finish = (value) => {
      if (settled) {
        return;
      }
      settled = true;
      image.onload = image.onerror = null;
      resolve(value);
    };
    const timer = setTimeout(() => finish(null), timeoutMs);
    image.onload = () => {
      clearTimeout(timer);
      finish(aspectFromSize(image.naturalWidth, image.naturalHeight));
    };
    image.onerror = () => {
      clearTimeout(timer);
      finish(null);
    };
    image.referrerPolicy = "no-referrer";
    image.src = url;
  });
}

/**
 * @param {string} videoId
 * @param {{store?: Storage, probe?: (url: string) => Promise<string|null>, timeoutMs?: number}} options
 * @returns {Promise<string|null>} "w / h"，取不到为 null
 */
export async function resolveYoutubeAspect(videoId, options = {}) {
  if (!videoId || !/^[A-Za-z0-9_-]{6,}$/.test(videoId)) {
    return null;
  }
  const cache = safeStore(options.store ?? globalThis.localStorage);
  const key = `${CACHE_PREFIX}${videoId}`;
  const cached = cache.get(key);
  if (cached) {
    return cached;
  }
  const probe =
    options.probe ??
    ((url) => probeThumbnail(url, options.timeoutMs ?? PROBE_TIMEOUT_MS));
  const aspect = await probe(`https://i.ytimg.com/vi/${videoId}/oar2.jpg`);
  if (aspect) {
    cache.set(key, aspect);
  }
  return aspect;
}
