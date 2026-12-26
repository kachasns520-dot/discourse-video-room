import { allowedFileUrl } from "./video-sources.js";

/**
 * 分类列表 → 视频房间要的那几条字段。
 *
 * 列表页与「加载更多」都拿 /c/<id>.json 的同一份结构，
 * 所以映射只写一份：路由首屏与翻页共用，避免两套代码。
 */

// 站内封面可能写成 //localhost:3000/... 这种旧主机名，交给浏览器会变成破图。
// 站外地址（YouTube 的 i.ytimg.com）必须原样保留：之前一律拼成本站 origin，
// 结果是 /vi/xxx.jpg 这种 404 地址，卡片全变空块。
export function coverUrl(url) {
  if (!url) {
    return null;
  }
  try {
    const parsed = new URL(url, window.location.origin);
    if (parsed.origin === window.location.origin) {
      return parsed.origin + parsed.pathname + parsed.search;
    }
    return parsed.toString();
  } catch {
    return null;
  }
}
/**
 * 站内媒体地址的归一化。
 *
 * 与 video-sources.js 里那条 mediaUrl 同一套判据：只认路径扩展名，
 * 相对地址补成本站绝对地址（老帖子里是 /kpann-hls/index.m3u8 这种），
 * 站外原样保留。服务端存的 video_id 可能是完整的（<video src> 那种）
 * 也可能是相对路径（<a href> 那种），这里统一收口。
 */
function mediaSrc(value) {
  if (!value) {
    return null;
  }
  try {
    const url = new URL(value, window.location.origin);
    return url.toString();
  } catch {
    return value;
  }
}

/**
 * 服务端给的分集清单 → 前端播放器要的结构。
 *
 * 字段名对齐 videoSources 的输出（kind / videoId / title / cover / src / embed），
 * 这样合集抽屉与换集只认一套结构，不用判断数据是从正文解析来的还是接口给的。
 */
// 推荐流只放真的有视频的帖：分类说明帖（meta.kind 为 null 且没有分集）
// 和坏帖（首楼已删、既无 meta 也无分集）不该被当成视频展示。
export function isVideoTopic(topic) {
  if (!topic) {
    return false;
  }
  const episodes = Array.isArray(topic.video_room_episodes)
    ? topic.video_room_episodes
    : [];
  return Boolean(topic.video_room_meta?.kind || episodes.length > 0);
}

function safeCover(value, allowedHosts) {
  const url = coverUrl(value);
  if (!url) {
    return null;
  }
  return allowedFileUrl(url, allowedHosts) ? url : null;
}

export function mapEpisodes(list, allowedHosts = "") {
  if (!Array.isArray(list)) {
    return [];
  }
  const base = typeof window !== "undefined" ? window.location.origin : "";

  return list
    .map((episode) => {
      const kind = episode.kind;
      let embed = null;
      if (kind === "youtube" && episode.video_id) {
        embed =
          "https://www.youtube-nocookie.com/embed/" +
          episode.video_id +
          "?rel=0&enablejsapi=1&origin=" +
          encodeURIComponent(base);
      } else if (kind === "bilibili" && episode.video_id) {
        const param = String(episode.video_id).startsWith("av")
          ? "aid=" + String(episode.video_id).slice(2)
          : "bvid=" + episode.video_id;
        embed =
          "https://player.bilibili.com/player.html?" + param + "&autoplay=0";
      }

      let src = null;
      if (kind === "file") {
        src = mediaSrc(episode.video_id);
        // 和旧的前端解析路径共用同一份外链白名单：服务端解析漏掉的
        // 内网/外站地址，到了浏览器这一层也要拦下来。
        if (!src || !allowedFileUrl(src, allowedHosts)) {
          return null;
        }
      }

      const cover =
        kind === "file"
          ? safeCover(episode.cover, allowedHosts)
          : coverUrl(episode.cover);

      return {
        kind,
        // 站内视频：video_id 存的就是播放地址（服务端按同一套判据解析出来的），
        // 直接当 src 用；跨域源 videoId 是平台自身的号，走 embed。
        videoId: kind === "file" ? null : episode.video_id,
        title: episode.title || null,
        cover,
        duration: episode.duration_seconds ?? null,
        src,
        embed,
      };
    })
    .filter(Boolean);
}

/**
 * @param {object} payload /c/<id>.json 的返回
 * @param {{withExcerpt?: boolean}} options 沉浸式要多带正文与作者，右栏列表不需要
 */
export default function mapTopics(
  payload,
  { withExcerpt = false, allowedHosts = "" } = {}
) {
  const users = new Map((payload?.users || []).map((user) => [user.id, user]));

  return (payload?.topic_list?.topics || [])
    .filter(isVideoTopic)
    .map((topic) => {
      const poster = topic.posters?.[0];
      const user = poster ? users.get(poster.user_id) : null;
      const episodes = mapEpisodes(topic.video_room_episodes, allowedHosts);
      const meta = topic.video_room_meta;
      const cover =
        meta?.kind === "file"
          ? safeCover(meta.cover_url, allowedHosts)
          : coverUrl(meta?.cover_url || topic.image_url);
      const base = {
        id: topic.id,
        slug: topic.slug,
        title: topic.title,
        // 封面优先读插件抓的（video_room_meta.cover_url），
        // 核心的 image_url 只作回退：视频帖的封面不是首楼图片，
        // 是 B 站接口 / YouTube 固定地址那张。
        cover,
        views: topic.views || 0,
        // 服务端按集整理好的那份（带标题与封面）。列表里就带上，
        // 沉浸式切屏时合集入口能立刻显示「1/4」，不用等 /t/<id>.json。
        episodes,
      };

      if (!withExcerpt) {
        return {
          ...base,
          username: user?.username || null,
          // 时长优先读本插件自己的字段（video_room_meta.duration_seconds），
          // 老字段只作为过渡期的回退。
          duration:
            topic.video_room_meta?.duration_seconds ??
            topic.kpann_duration ??
            null,
        };
      }

      return {
        ...base,
        // 「更多视频」的说明要跟视频内页主帖一致：服务端给的是首楼完整的 cooked
        // （不截断、不压平换行）。老接口没有这个字段时才退回摘要。
        body: topic.video_room_body || null,
        excerpt: topic.video_room_excerpt || topic.excerpt || "",
        likes: topic.like_count || 0,
        replies: Math.max(0, (topic.posts_count || 1) - 1),
        createdAt: topic.created_at || null,
        author: user
          ? {
              username: user.username,
              id: user.id,
              avatar_template: user.avatar_template,
            }
          : null,
      };
    });
}
