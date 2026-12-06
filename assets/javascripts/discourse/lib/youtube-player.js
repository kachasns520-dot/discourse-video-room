/**
 * YouTube 播放器：把「现在播到第几秒 / 在不在播」交给弹幕层。
 *
 * 走官方 IFrame Player API（https://developers.google.com/youtube/iframe_api_reference）：
 * 加载 www.youtube.com/iframe_api，用 new YT.Player(容器) 在页面里建播放器，
 * 之后 getCurrentTime() / getPlayerState() 都是本地同步调用，onStateChange 由它主动推。
 *
 * 为什么不用 postMessage 手拼 widget 协议：那是内部协议，没有对外承诺；
 * 实测同一个 iframe 上有时握手成功、有时一条回包都收不到，拿不到进度弹幕就不动。
 *
 * 只负责 YouTube。站内 <video> 直接读元素，B 站外链读不到进度（跨域且无接口）。
 */

const API_SRC = "https://www.youtube.com/iframe_api";

// 全局只加载一次：多个播放器（视频内页 + 沉浸页）共用同一份脚本
let apiPromise = null;

function loadApi() {
  if (window.YT && window.YT.Player) {
    return Promise.resolve(window.YT);
  }
  if (apiPromise) {
    return apiPromise;
  }

  apiPromise = new Promise((resolve, reject) => {
    const previous = window.onYouTubeIframeAPIReady;
    window.onYouTubeIframeAPIReady = () => {
      if (typeof previous === "function") {
        try {
          previous();
        } catch {
          // 别的插件注册的回调出错不影响我们
        }
      }
      resolve(window.YT);
    };

    const tag = document.createElement("script");
    tag.src = API_SRC;
    tag.async = true;
    tag.onerror = () => {
      apiPromise = null;
      reject(new Error("youtube iframe api failed to load"));
    };
    document.head.appendChild(tag);
  });

  return apiPromise;
}

/** 从 embed 地址里取视频 id：/embed/<id>?... */
export function youtubeIdFromEmbed(embed) {
  const match = String(embed || "").match(/\/embed\/([A-Za-z0-9_-]{6,})/);
  return match ? match[1] : null;
}

export default class YoutubePlayer {
  /**
   * @param {HTMLElement} host 播放器挂载点（一个空 div，由 YT.Player 自己在里面建 iframe）
   * @param {string} videoId
   * @param {{onStateChange?: (state:number)=>void}} options
   */
  constructor(host, videoId, options = {}) {
    this.host = host;
    this.videoId = videoId;
    this.onStateChange = options.onStateChange || null;

    this.ready = false;
    this.playing = false;
    this.destroyed = false;
    this.player = null;

    loadApi()
      .then((YT) => this.#create(YT))
      .catch(() => {
        // 脚本被挡（离线 / 广告拦截）时不留异常：弹幕按「读不到进度」处理
        this.ready = false;
      });
  }

  /** 真正的 iframe 节点（YT.Player 建好之后才有）；只在需要量尺寸时用 */
  get frameElement() {
    try {
      return this.player?.getIframe?.() || null;
    } catch {
      return null;
    }
  }

  /** 当前秒数；没准备好就是 0 */
  currentTime() {
    if (!this.ready || !this.player) {
      return 0;
    }
    try {
      return this.player.getCurrentTime() || 0;
    } catch {
      return 0;
    }
  }

  /** 官方接口是本地同步读，不需要再问一遍；保留这个方法给旧调用点 */
  queryTime() {}

  seek(seconds) {
    if (!this.ready || !this.player) {
      return;
    }
    try {
      this.player.seekTo(seconds, true);
    } catch {
      // 未就绪时 seek 会抛，忽略
    }
  }

  play() {
    if (!this.ready || !this.player) {
      return;
    }
    try {
      this.player.playVideo();
    } catch {
      // 同上
    }
  }

  pause() {
    if (!this.ready || !this.player) {
      return;
    }
    try {
      this.player.pauseVideo();
    } catch {
      // 同上
    }
  }

  destroy() {
    this.destroyed = true;
    this.ready = false;
    this.playing = false;
    try {
      this.player?.destroy?.();
    } catch {
      // 已经不在文档里时会抛
    }
    this.player = null;
    this.host = null;
  }

  #create(YT) {
    if (this.destroyed || !this.host) {
      return;
    }

    this.player = new YT.Player(this.host, {
      videoId: this.videoId,
      width: "100%",
      height: "100%",
      playerVars: {
        rel: 0,
        playsinline: 1,
        origin: window.location.origin,
      },
      events: {
        onReady: () => {
          this.ready = true;
        },
        onStateChange: (event) => {
          // 1 = playing，其余（0 结束 / 2 暂停 / 3 缓冲 / 5 待播）都算没在走
          this.playing = event.data === 1;
          if (this.onStateChange) {
            this.onStateChange(event.data);
          }
        },
      },
    });
  }
}
