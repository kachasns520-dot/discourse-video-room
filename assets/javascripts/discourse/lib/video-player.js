/**
 * 播放器的统一接口。页面只认 currentTime / playing / play / pause，
 * 底下是站内 <video>、HLS、YouTube 官方 API 还是 B 站 iframe 由这里决定。
 *
 * 跨域的两家（YouTube / B 站）读不到进度，只能单向发命令；
 * 这里如实标出来（seekable = false），免得调用方以为能写。
 */

import YoutubePlayer, { youtubeIdFromEmbed } from "./youtube-player.js";

const HLS_SCRIPT = "/plugins/discourse-video-room/javascripts/hls.light.min.js";
let hlsPromise = null;

function loadHls() {
  if (window.Hls) {
    return Promise.resolve(window.Hls);
  }
  hlsPromise ||= new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = HLS_SCRIPT;
    script.onload = () => resolve(window.Hls);
    script.onerror = () => reject(new Error("hls.js failed to load"));
    document.head.appendChild(script);
  });
  return hlsPromise;
}

function isHlsSource(src) {
  return /\.m3u8(\?|$)/i.test(src || "");
}

/** 站内 <video>，含站内上传与 m3u8。 */
export class FilePlayer {
  constructor(video, { onEnded, onPlayBlocked } = {}) {
    this.video = video;
    this.kind = "file";
    this.seekable = true;
    this.onPlayBlocked = onPlayBlocked || null;
    this.playBlocked = false;
    // 一集播完的回调。站内 <video> 自己会发 ended，直接挂上就行。
    this.endedHandler = onEnded ? () => onEnded() : null;
    if (this.endedHandler) {
      video?.addEventListener?.("ended", this.endedHandler);
    }
    this.hls = null;
    // 核心白名单只放行 source[src]，地址常在子节点里。
    this.src =
      video.getAttribute("src") ||
      video.querySelector("source[src]")?.getAttribute("src") ||
      "";
    if (isHlsSource(this.src)) {
      this.#attachHls(video);
    }
  }

  get ready() {
    return this.video?.readyState >= 1;
  }

  get playing() {
    return !!this.video && !this.video.paused && !this.video.ended;
  }

  get currentTime() {
    return this.video?.currentTime || 0;
  }

  get duration() {
    return this.video?.duration || 0;
  }

  get muted() {
    return !!this.video?.muted;
  }

  setMuted(value) {
    if (this.video) {
      this.video.muted = value;
    }
  }

  play() {
    const video = this.video;
    if (!video) {
      return Promise.resolve();
    }
    try {
      const result = video.play?.();
      if (result && typeof result.then === "function") {
        return result.then(
          () => {
            this.playBlocked = false;
          },
          () => this.#markBlocked()
        );
      }
      this.playBlocked = false;
      return Promise.resolve();
    } catch {
      this.#markBlocked();
      return Promise.resolve();
    }
  }

  pause() {
    this.video?.pause?.();
  }

  seek(seconds) {
    if (this.video) {
      this.video.currentTime = seconds;
    }
  }

  destroy() {
    if (this.video && this.endedHandler) {
      this.video.removeEventListener?.("ended", this.endedHandler);
    }
    this.endedHandler = null;
    this.hls?.destroy?.();
    this.hls = null;
    this.video = null;
  }

  #markBlocked() {
    this.playBlocked = true;
    this.onPlayBlocked?.();
  }

  // Chrome 对 m3u8 的 canPlayType 返回 "maybe" 但实际播不了，
  // 判据只能用 Hls.isSupported()（Safari 没有 MSE，返回 false，走原生）。
  async #attachHls(video) {
    const Hls = await loadHls().catch(() => null);
    if (!Hls?.isSupported()) {
      return;
    }
    this.hls?.destroy?.();
    this.hls = new Hls({ enableWorker: false, lowLatencyMode: false });
    this.hls.loadSource(this.src);
    this.hls.attachMedia(video);
  }
}

/** YouTube：官方 IFrame API，能读进度。 */
export class YouTubePlayer {
  constructor(host, embed, { onEnded } = {}) {
    this.kind = "youtube";
    this.seekable = true;
    // 官方 IFrame API 的 onStateChange：0 = ended
    this.player = new YoutubePlayer(host, youtubeIdFromEmbed(embed), {
      onStateChange: (state) => {
        if (state === 0) {
          onEnded?.();
        }
      },
    });
  }

  get ready() {
    return !!this.player?.ready;
  }

  get playing() {
    return !!this.player?.playing;
  }

  get currentTime() {
    return this.player?.currentTime?.() || 0;
  }

  get duration() {
    return this.player?.duration?.() || 0;
  }

  get muted() {
    return false;
  }

  setMuted() {}

  play() {
    this.player?.play?.();
  }

  pause() {
    this.player?.pause?.();
  }

  seek(seconds) {
    this.player?.seek?.(seconds);
  }

  destroy() {
    this.player?.destroy?.();
    this.player = null;
  }
}

/** B 站：跨域 iframe，读不到进度也写不了，只能发暂停/继续。 */
export class BilibiliPlayer {
  constructor(iframe) {
    this.kind = "bilibili";
    this.seekable = false;
    this.iframe = iframe;
  }

  get ready() {
    return true;
  }

  get playing() {
    return false;
  }

  get currentTime() {
    return 0;
  }

  get duration() {
    return 0;
  }

  get muted() {
    return false;
  }

  setMuted() {}

  play() {
    this.#post({ type: "play" });
  }

  pause() {
    this.#post({ type: "pause" });
  }

  seek() {}

  destroy() {
    this.iframe = null;
  }

  #post(payload) {
    try {
      const origin = new URL(this.iframe.getAttribute("src"), location.origin)
        .origin;
      this.iframe.contentWindow?.postMessage(JSON.stringify(payload), origin);
    } catch {
      // 跨域发不出去就算了，播放器自己的按钮还在
    }
  }
}

/**
 * 按视频来源挑一个实现。
 * @param {{kind:string, src?:string, embed?:string}} video
 * @param {{videoElement?:HTMLVideoElement, youtubeHost?:HTMLElement, iframe?:HTMLIFrameElement}} elements
 */
export function createPlayer(video, elements) {
  const onEnded = elements?.onEnded;
  switch (video?.kind) {
    case "bilibili":
      // B 站跨域 iframe 读不到播完事件，这条回调对它没有意义
      return elements.iframe ? new BilibiliPlayer(elements.iframe) : null;
    case "youtube":
      return elements.youtubeHost
        ? new YouTubePlayer(elements.youtubeHost, video.embed, { onEnded })
        : null;
    default:
      return elements.videoElement
        ? new FilePlayer(elements.videoElement, {
            onEnded,
            onPlayBlocked: elements.onPlayBlocked,
          })
        : null;
  }
}
