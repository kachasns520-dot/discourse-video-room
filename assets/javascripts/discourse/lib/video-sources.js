/**
 * 从首楼 HTML 里按出现顺序取出这一帖的全部视频。
 *
 * 白名单三类节点，都是核心自己渲染出来的：
 *   1. div.video-placeholder-container[data-video-src]  站内上传的 mp4 / webm
 *   2. video[src] 或 video source[src]                    直接写了地址的 video
 *   3. .youtube-onebox[data-video-id] / 站外 onebox 卡片  站外视频
 *
 * 不自己解析地址、不猜 provider，认不出就跳过。
 * 封面与标题也一起取出来（合集抽屉要显示缩略图与这一集自己的名字）。
 */

const BILIBILI_BV = /(BV[0-9A-Za-z]{10})/;
const BILIBILI_AV = /\/video\/av(\d+)/i;
// 视频的身份是地址本身。同一个 m3u8 在正文里可能是 <video><source>、
// 可能是 onebox 卡片、也可能只是个 <a>（前面有字时核心就降级成普通链接），
// 三种载体说的都是同一条视频，判定只看 pathname 的扩展名。
const MEDIA_FILE = /\.(mp4|webm|m4v|mov|ogv|m3u8)$/i;

function mediaUrl(href) {
  if (!href) {
    return null;
  }
  try {
    const url = new URL(href, window.location.origin);
    return MEDIA_FILE.test(url.pathname) ? url.toString() : null;
  } catch {
    return null;
  }
}

function bilibiliFromLink(href) {
  if (!href || !/bilibili\.com|b23\.tv/.test(href)) {
    return null;
  }
  const bv = href.match(BILIBILI_BV);
  if (bv) {
    return {
      kind: "bilibili",
      title: null,
      cover: null,
      embed: "https://player.bilibili.com/player.html?autoplay=0&bvid=" + bv[1],
      src: null,
    };
  }
  const av = href.match(BILIBILI_AV);
  if (av) {
    return {
      kind: "bilibili",
      title: null,
      cover: null,
      embed: "https://player.bilibili.com/player.html?autoplay=0&aid=" + av[1],
      src: null,
    };
  }
  return null;
}

// YouTube 竖屏（Shorts）。跨域 iframe 读不到画面尺寸，
// 但 Shorts 的地址形态是稳定的：/shorts/<id>。onebox 卡片本身不带这个信息，
// 所以同一屏还要看正文里有没有指向它的 /shorts/ 链接。
const YOUTUBE_SHORTS = /youtube\.com\/shorts\/([A-Za-z0-9_-]{6,})/i;

function absolute(url) {
  if (!url) {
    return null;
  }
  try {
    const parsed = new URL(url, window.location.origin);
    // 老帖子里写着 //localhost:3000/uploads/... ，主机名要换成本站，否则是新图。
    // 但站外地址（如 https://dubo.oulehdtv.tv/....m3u8）必须原样保留：
    // 原来这里一律改写成「本站 origin + 路径」，外链 m3u8 就变成 404。
    if (parsed.origin === window.location.origin) {
      return parsed.origin + parsed.pathname + parsed.search;
    }
    return parsed.toString();
  } catch {
    return url;
  }
}

function textOf(node) {
  const value = node?.textContent?.replace(/\s+/g, " ").trim();
  if (!value) {
    return null;
  }
  // onebox 的标题尾巴会挂着站点名（…_哔哩哔哩_bilibili），合集里只留作品名
  const cleaned = value
    .replace(/(?:[_-]{0,2}(?:哔哩哔哩|bilibili))+$/i, "")
    .replace(/[\s_-]+$/, "")
    .trim();
  return cleaned || null;
}

/**
 * @param {string} cooked 首楼 HTML
 * @returns {Array<{kind:string,title:string|null,cover:string|null,src:string|null,embed:string|null}>}
 */
export default function videoSources(cooked, allowedHosts = "") {
  if (!cooked) {
    return [];
  }

  const doc = new DOMParser().parseFromString(cooked, "text/html");
  const found = [];

  // 同一条视频可能同时出现在 <video> 与它里面的 <a> 里，按地址收一次。
  const addFile = (href, title, cover) => {
    const src = mediaUrl(href);
    if (!src || found.some((item) => item.src === src)) {
      return;
    }
    found.push({
      kind: "file",
      title: title || null,
      cover: absolute(cover),
      src,
      embed: null,
    });
  };

  // 用一次遍历保持文档顺序：TreeWalker 比逐类 querySelector 再比位置稳。
  const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_ELEMENT);
  let node = walker.currentNode;

  while (node) {
    const el = node;

    if (el.classList?.contains("kpv-source-line")) {
      // 服务端把「只有一行视频地址」的段落标了 kpv-source-line：
      // 相对地址（/kpv-test.mp4）不会被核心变成 <a>，只能从这里读文本。
      const href = textOf(el);
      if (href) {
        if (mediaUrl(href)) {
          addFile(href, null, null);
        } else {
          const info = bilibiliFromLink(href);
          if (info && !found.some((item) => item.embed === info.embed)) {
            found.push(info);
          }
        }
      }
    } else if (el.classList?.contains("video-placeholder-container")) {
      addFile(el.dataset.videoSrc, null, el.dataset.videoThumbnail);
    } else if (el.tagName === "VIDEO") {
      // <video> 可能把地址写在 <source src> 里（核心上传后会这么渲染），
      // 只读 video[src] 会整条认不出来。
      addFile(
        el.getAttribute("src") ||
          el.querySelector("source[src]")?.getAttribute("src"),
        el.getAttribute("title") || el.dataset.title,
        el.getAttribute("poster")
      );
    } else if (el.classList?.contains("youtube-onebox")) {
      const id = el.dataset.videoId;
      if (id) {
        found.push({
          kind: "youtube",
          videoId: id,
          vertical: false,
          title: el.dataset.videoTitle || null,
          cover: absolute(el.querySelector("img")?.getAttribute("src") || null),
          src: null,
          // enablejsapi=1 + origin 是读播放进度（弹幕按真实时间排期）的前提
          embed:
            "https://www.youtube-nocookie.com/embed/" +
            id +
            "?rel=0&enablejsapi=1&origin=" +
            encodeURIComponent(window.location.origin),
        });
      }
    } else if (el.tagName === "IFRAME") {
      // 核心把 B 站渲染成 <iframe class="bilibili-onebox" src="...bvid=BVxxx">：
      // BV 号在 src 的查询参数里，既没有 <a> 也没有 aside.onebox。
      // 只认 <a href> 的话这整帖一条视频都抽不出来，播放器就不显示（实测）。
      const src = el.getAttribute("src") || "";
      if (/bilibili\.com|b23\.tv/.test(src)) {
        const info = bilibiliFromLink(src);
        if (info && !found.some((item) => item.embed === info.embed)) {
          // 复用页面上这颗 iframe 自己的播放器地址，比自己拼更准
          info.embed = src;
          found.push(info);
        }
      }
    } else if (el.tagName === "ASIDE" && el.classList?.contains("onebox")) {
      // B 站这类站外卡片：标题在 h3 的链接里，封面在 .aspect-image 的图上
      const link = el.querySelector(
        "a[href*='bilibili.com'], a[href*='b23.tv']"
      );
      const info = bilibiliFromLink(link?.getAttribute("href"));
      if (info) {
        info.title =
          textOf(el.querySelector(".onebox-body h3 a")) ||
          textOf(el.querySelector(".onebox-body h3")) ||
          el.dataset.videoTitle ||
          null;
        info.cover = absolute(
          el.querySelector(".aspect-image img")?.getAttribute("src") ||
            el.querySelector(".onebox-body img")?.getAttribute("src") ||
            null
        );
        if (!found.some((item) => item.embed === info.embed)) {
          found.push(info);
        }
      }
    } else if (el.tagName === "A") {
      const href = el.getAttribute("href");
      if (mediaUrl(href)) {
        addFile(href, null, null);
      } else {
        const info = bilibiliFromLink(href);
        if (info && !found.some((item) => item.embed === info.embed)) {
          found.push(info);
        }
      }
    }

    node = walker.nextNode();
  }

  // Shorts：正文里那条 /shorts/<id> 链接决定这一支是不是竖屏。
  doc.querySelectorAll("a[href]").forEach((anchor) => {
    const match = anchor.getAttribute("href").match(YOUTUBE_SHORTS);
    if (!match) {
      return;
    }
    const target = found.find(
      (item) => item.kind === "youtube" && item.videoId === match[1]
    );
    if (target) {
      target.vertical = true;
    }
  });

  return found.filter(
    (item) => item.kind !== "file" || allowedFileUrl(item.src, allowedHosts)
  );
}

// 域名只做精确匹配，evil-example.com 和 a.example.com 不等于 example.com。
export function allowedFileUrl(
  value,
  allowedHosts = "",
  origin = window.location.origin
) {
  try {
    const url = new URL(value, origin);
    if (
      !value ||
      !["http:", "https:"].includes(url.protocol) ||
      url.username ||
      url.password
    ) {
      return false;
    }
    if (url.origin === origin) {
      return true;
    }
    const hosts = String(allowedHosts)
      .split("|")
      .map((host) => host.toLowerCase().replace(/\.$/, ""));
    return hosts.includes(url.hostname.toLowerCase().replace(/\.$/, ""));
  } catch {
    return false;
  }
}
