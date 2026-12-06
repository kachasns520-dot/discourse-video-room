/* eslint-disable ember/no-observers -- composer.composeState 是核心 Composer 的 classic 属性，没有可订阅的 tracked 版本 */
import { addObserver, removeObserver } from "@ember/object/observers";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import PreloadStore from "discourse/lib/preload-store";
import DiscourseURL from "discourse/lib/url";
import Composer from "discourse/models/composer";

/**
 * 把已经拿到的 /t/<id>.json 交给核心的缓存，后面谁再要这一帖就直接命中。
 *
 * 核心的 loadTopicView 先查 PreloadStore（key 是 topic_<id>），命中就不发请求。
 * 沉浸页与桌面页为了画头像 / 点赞数已经拉过一次，不拨过来的话，
 * 评论区会自己再拉一次同一份数据 —— 一个面板要等两个来回。
 */
export function primeTopicCache(topicId, json) {
  if (!topicId || !json) {
    return;
  }
  PreloadStore.store(`topic_${topicId}`, json);
}

/**
 * 评论区（视频页与沉浸页共用）。
 *
 * 回复一律用核心的帖子卡片渲染：卡片自带点赞、引用、编辑、举报、图片灯箱，
 * 所以这里不重画任何一条回复，只负责把这一帖的帖子流拉回来、把卡片要的回调接上。
 *
 * 首楼不显示（评论区只列回复）。作者/权限一律由服务端在帖子流里给出，
 * 不自己算 can_edit / can_delete。
 */
const REPLY_LIMIT_STEP = 8;

// /t/slug/123 与 /t/123/4 都要认
function matchTopicLink(path) {
  const match = String(path).match(/^\/t\/(?:[^/]+\/)?(\d+)(?:\/(\d+))?/);
  if (!match) {
    return null;
  }
  return {
    topicId: Number(match[1]),
    postNumber: match[2] ? Number(match[2]) : null,
  };
}

export default class RoomComments {
  replyToTopic = () => this.#component.composer.open(this.#composerOptions());

  replyToPost = (post) => {
    if (!post) {
      return;
    }
    return this.#component.composer.open(this.#composerOptions({ post }));
  };

  editPost = (post) => {
    if (!post) {
      return;
    }
    return this.#component.composer.open({
      post,
      action: Composer.EDIT,
      draftKey: (post.topic && post.topic.draft_key) || "topic_" + this.topicId,
      draftSequence: (post.topic && post.topic.draft_sequence) || 0,
      skipJumpOnSave: true,
    });
  };

  deletePost = (post) => {
    if (!post || !post.can_delete) {
      return;
    }
    const component = this.#component;
    component.dialog.yesNoConfirm({
      message: component.i18n("post.confirm_delete"),
      didConfirm: async () => {
        try {
          await post.destroy(component.currentUser);
        } catch (error) {
          popupAjaxError(error);
          post.undoDeleteState();
        }
      },
    });
  };

  recoverPost = (post) => post && post.recover();

  toggleWiki = (post) => post && post.updatePostField("wiki", !post.wiki);

  togglePostType = (post) => {
    if (!post) {
      return;
    }
    const types = this.#component.site.post_types;
    const next =
      post.post_type === types.moderator_action
        ? types.regular
        : types.moderator_action;
    return post.updatePostField("post_type", next);
  };

  lockPost = (post) => post && post.updatePostField("locked", true);

  unlockPost = (post) => post && post.updatePostField("locked", false);

  rebakePost = (post) => post && post.rebake();

  unhidePost = (post) => post && post.unhide();

  expandHidden = (post) => post && post.expandHidden();

  // 管理动作（改归属、发徽章、永久删除、邀请、多选）不在评论面板里做，
  // 统一退回帖子页，交给核心自己的界面。
  openFull = () =>
    this.#component.args.openTopic && this.#component.args.openTopic();

  noop = () => {};

  // 编辑器关掉（回复已保存或取消）时重新拉一遍帖子流，新回复立刻出现。
  handleComposerState = () => {
    const component = this.#component;
    const state =
      component.composer.model && component.composer.model.composeState;
    const closed = !state || state === Composer.CLOSED;
    if (closed) {
      this.reload();
    }
  };

  #component;

  constructor(component) {
    this.#component = component;
  }

  get component() {
    return this.#component;
  }

  get store() {
    return this.#component.store;
  }

  get topic() {
    return this.#component.commentsTopic;
  }

  get topicId() {
    return this.#component.commentsTopicId;
  }

  get postStream() {
    return this.topic?.postStream;
  }

  get posts() {
    const all = (this.postStream?.posts || []).filter(
      (post) => post.post_number > 1
    );
    return all.slice(0, this.#component.renderLimit);
  }

  get tuples() {
    const posts = this.posts;
    return posts.map((post, index) => ({
      post,
      prevPost: index > 0 ? posts[index - 1] : null,
      nextPost: index < posts.length - 1 ? posts[index + 1] : null,
    }));
  }

  get replyCount() {
    const total = this.topic?.posts_count;
    return total > 0 ? Math.max(0, total - 1) : 0;
  }

  get canCreatePost() {
    return !!this.topic?.details?.can_create_post;
  }

  get hasMore() {
    const loaded = (this.postStream?.posts || []).filter(
      (post) => post.post_number > 1
    ).length;
    return loaded > this.#component.renderLimit;
  }

  async load() {
    const component = this.#component;
    component.commentsLoading = true;
    component.commentsError = null;

    try {
      const topic = this.store.createRecord("topic", {
        id: this.topicId,
        slug: component.commentsSlug || "",
      });
      // forceLoad: false —— 如果调用方（沉浸页 / 桌面页）已经把 /t/<id>.json
      // 拨进 PreloadStore，这里就直接用那一份，不再发一次同样的请求。
      // 之前写 forceLoad: true 会绕过缓存，导致开一个面板跑两个来回。
      await topic.postStream.refresh({
        track_visit: false,
        nearPost: 2,
      });
      component.commentsTopic = topic;
      component.renderLimit = REPLY_LIMIT_STEP;
    } catch (error) {
      component.commentsError = String(error?.message ?? error);
    } finally {
      component.commentsLoading = false;
    }
  }

  async reload() {
    if (!this.postStream) {
      return this.load();
    }
    try {
      await this.postStream.refresh({
        forceLoad: true,
        track_visit: false,
        nearPost: 2,
      });
      // 刷新之后要能看到新回复：把渲染上限抬到已加载的全部回复
      const loaded = (this.postStream?.posts || []).filter(
        (post) => post.post_number > 1
      ).length;
      this.#component.renderLimit = Math.max(REPLY_LIMIT_STEP, loaded);
    } catch (error) {
      popupAjaxError(error);
    }
  }

  showMore() {
    this.#component.renderLimit += REPLY_LIMIT_STEP;
  }

  // 面板里直接发一条评论：不弹整个编辑器，调 /posts.json 发在当前话题下。
  // 发完重新拉一遍帖子流，新回复立刻出现在列表里。
  async sendReply(raw) {
    const body = String(raw || "").trim();
    if (!body || !this.topicId) {
      return;
    }
    await ajax("/posts.json", {
      type: "POST",
      data: { topic_id: this.topicId, raw: body, reply_to_post_number: null },
    });
    await this.reload();
  }

  watchRouting() {
    const component = this.#component;
    if (component.routeToPatched) {
      return;
    }
    component.routeToPatched = {
      original: DiscourseURL.routeTo.bind(DiscourseURL),
    };
    const original = component.routeToPatched.original;
    DiscourseURL.routeTo = (path, opts) => {
      const match = matchTopicLink(path);
      if (match && String(match.topicId) === String(this.topicId)) {
        this.reload();
        return Promise.resolve();
      }
      return original(path, opts);
    };
  }

  unwatchRouting() {
    const component = this.#component;
    if (!component.routeToPatched) {
      return;
    }
    DiscourseURL.routeTo = component.routeToPatched.original;
    component.routeToPatched = null;
  }

  watchComposer() {
    addObserver(
      this.#component.composer,
      "model.composeState",
      this.handleComposerState
    );
  }

  unwatchComposer() {
    removeObserver(
      this.#component.composer,
      "model.composeState",
      this.handleComposerState
    );
  }

  // 卡片要的回调
  #composerOptions(extra = {}) {
    const topic = this.topic;
    return Object.assign(
      {
        action: Composer.REPLY,
        draftKey: (topic && topic.draft_key) || "topic_" + this.topicId,
        draftSequence: (topic && topic.draft_sequence) || 0,
        topic,
        skipJumpOnSave: true,
      },
      extra
    );
  }
}
