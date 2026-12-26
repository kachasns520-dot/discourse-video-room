/**
 * 帖子级操作：点赞、收藏、关注。三个页面各写了一遍，抽出来共用。
 *
 * 全部走 Discourse 自己的接口，不自建计数；返回值是操作后的状态，
 * 由调用方决定怎么显示（图标亮不亮、数字变不变）。
 */

import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";

const LIKE_ACTION = 2;

/** @returns {Promise<{liked:boolean, count:number}|null>} */
export async function toggleLike(post, liked) {
  if (!post?.id) {
    return null;
  }

  try {
    if (liked) {
      await ajax(`/post_actions/${post.id}.json`, {
        type: "DELETE",
        data: { post_action_type_id: LIKE_ACTION },
      });
      const count = Math.max(0, (post.like_count || 0) - 1);
      post.like_count = count;
      return { liked: false, count };
    }

    const result = await ajax("/post_actions.json", {
      type: "POST",
      data: {
        id: post.id,
        post_action_type_id: LIKE_ACTION,
        flag_topic: false,
      },
    });
    const summary = (result?.actions_summary || []).find(
      (row) => row.id === LIKE_ACTION
    );
    const count = summary?.count ?? (post.like_count || 0) + 1;
    post.like_count = count;
    return { liked: true, count };
  } catch (error) {
    popupAjaxError(error);
    return null;
  }
}

/** @returns {Promise<{bookmarked:boolean}|null>} */
export async function toggleBookmark(post, bookmarked) {
  if (!post?.id) {
    return null;
  }

  try {
    if (bookmarked) {
      if (post.bookmark_id) {
        await ajax(`/bookmarks/${post.bookmark_id}.json`, { type: "DELETE" });
      }
      post.bookmark_id = null;
      post.bookmarked = false;
      return { bookmarked: false };
    }

    const result = await ajax("/bookmarks.json", {
      type: "POST",
      data: { bookmarkable_id: post.id, bookmarkable_type: "Post" },
    });
    post.bookmark_id = result?.id ?? null;
    post.bookmarked = true;
    return { bookmarked: true };
  } catch (error) {
    popupAjaxError(error);
    return null;
  }
}

/** @returns {Promise<{following:boolean}|null>} */
export async function toggleFollow(topic, following) {
  if (!topic?.id) {
    return null;
  }

  try {
    // 核心的接口是 POST /t/:id/notifications，notification_level 2 = 关注动态。
    await ajax(`/t/${topic.id}/notifications`, {
      type: "POST",
      data: { notification_level: following ? 1 : 2 },
    });
    return { following: !following };
  } catch (error) {
    popupAjaxError(error);
    return null;
  }
}
