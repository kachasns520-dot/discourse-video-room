/**
 * 站内视频的时长回传。
 *
 * 为什么要在浏览器里做：<video> 的真实时长只有加载完 metadata 才知道，
 * 服务端解析 HTML 拿不到。所以前端读到一次，POST 给服务端存下来，
 * 列表卡片和合集抽屉下次就能直接显示。
 *
 * 同一个 topic 在一次会话里只发一次：换屏、重播、拖动都不该重复请求。
 * 失败静默：这只是把界面信息补全，不该打扰观众。
 */

const reported = new Set();

/**
 * @param {number} topicId
 * @param {HTMLVideoElement} element
 */
export function reportVideoDuration(topicId, element) {
  if (!topicId || reported.has(topicId)) {
    return;
  }

  const seconds = element.duration;
  // NaN / Infinity 是还没加载完或流式源，不报
  if (!Number.isFinite(seconds) || seconds <= 0) {
    return;
  }

  reported.add(topicId);

  const data = new FormData();
  data.append("duration_seconds", String(seconds));

  fetch(`/video-room/topic/${topicId}/duration`, {
    method: "POST",
    headers: {
      "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')
        ?.content,
    },
    body: data,
    credentials: "same-origin",
  }).catch(() => {
    // 失败了允许下次再试
    reported.delete(topicId);
  });
}
