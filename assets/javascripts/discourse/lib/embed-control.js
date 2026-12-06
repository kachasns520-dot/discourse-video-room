/**
 * 跨域 iframe 播放器（YouTube / B 站）的暂停与继续。
 *
 * 这两个外链播放器都没有给父页的官方暂停接口，能做的只有「尽量发命令」：
 *   - B 站外链播放器吃 `{type:"pause"}` / `{type:"play"}`；
 *   - YouTube 的 widget 协议吃 `{event:"command", func:"pauseVideo"}`。
 * 两条都是单向广播，成功与否拿不到回执（跨域也读不到播放状态），
 * 所以这里只负责把命令发出去，不假装知道结果。
 *
 * 站内 mp4 / HLS 不用这套，直接 video.pause() 就行。
 */

function post(iframe, payload, origin) {
  try {
    iframe?.contentWindow?.postMessage(JSON.stringify(payload), origin || "*");
    return true;
  } catch {
    return false;
  }
}

function embedOrigin(iframe) {
  try {
    return new URL(iframe?.getAttribute("src") || "", window.location.origin)
      .origin;
  } catch {
    return null;
  }
}

/**
 * @param {HTMLIFrameElement} iframe 页面里的那个外链播放器
 * @returns {{bilibili:boolean, youtube:boolean}} 发出去的命令落在哪一家
 */
export function pauseEmbed(iframe) {
  if (!iframe) {
    return { bilibili: false, youtube: false };
  }
  const src = iframe.getAttribute("src") || "";
  const origin = embedOrigin(iframe);
  const out = { bilibili: false, youtube: false };

  if (/bilibili\.com/.test(src)) {
    // 外链播放器只认这一种形状
    out.bilibili = post(iframe, { type: "pause" }, origin);
  }

  if (/youtube(-nocookie)?\.com/.test(src)) {
    // widget 协议：先握手再发命令，两条都发一遍，收不收由它
    post(iframe, { event: "listening", id: 1, channel: "widget" }, origin);
    out.youtube = post(
      iframe,
      {
        event: "command",
        func: "pauseVideo",
        args: [],
        id: 1,
        channel: "widget",
      },
      origin
    );
  }

  return out;
}

export function resumeEmbed(iframe) {
  if (!iframe) {
    return { bilibili: false, youtube: false };
  }
  const src = iframe.getAttribute("src") || "";
  const origin = embedOrigin(iframe);
  const out = { bilibili: false, youtube: false };

  if (/bilibili\.com/.test(src)) {
    out.bilibili = post(iframe, { type: "play" }, origin);
  }

  if (/youtube(-nocookie)?\.com/.test(src)) {
    out.youtube = post(
      iframe,
      {
        event: "command",
        func: "playVideo",
        args: [],
        id: 1,
        channel: "widget",
      },
      origin
    );
  }

  return out;
}
