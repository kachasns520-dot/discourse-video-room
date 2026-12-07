/**
 * 分类列表 → 视频房间要的那几条字段。
 *
 * 列表页与「加载更多」都拿 /c/<id>.json 的同一份结构，
 * 所以映射只写一份：路由首屏与翻页共用，避免两套代码。
 */

// 站内封面可能写成 //localhost:3000/... 这种旧主机名，交给浏览器会变成破图。
export function coverUrl(url) {
  if (!url) {
    return null;
  }
  try {
    const parsed = new URL(url, window.location.origin);
    return window.location.origin + parsed.pathname + parsed.search;
  } catch {
    return null;
  }
}

/**
 * @param {object} payload /c/<id>.json 的返回
 * @param {{withExcerpt?: boolean}} options 沉浸式要多带摘要与作者，右栏列表不需要
 */
export default function mapTopics(payload, { withExcerpt = false } = {}) {
  const users = new Map((payload?.users || []).map((user) => [user.id, user]));

  return (payload?.topic_list?.topics || []).map((topic) => {
    const poster = topic.posters?.[0];
    const user = poster ? users.get(poster.user_id) : null;
    const base = {
      id: topic.id,
      slug: topic.slug,
      title: topic.title,
      cover: coverUrl(topic.image_url),
      views: topic.views || 0,
    };

    if (!withExcerpt) {
      return {
        ...base,
        username: user?.username || null,
        // 时长优先读本插件自己的字段（video_room_meta.duration_seconds），
        // 老字段只作为过渡期的回退。
        duration:
          topic.video_room_meta?.duration_seconds ?? topic.kpann_duration ?? null,
      };
    }

    return {
      ...base,
      // 优先读插件给的摘要（保留段落换行）；核心的 topic.excerpt
      // 会把换行压成空格，长说明在卡片上变成一整坨。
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
