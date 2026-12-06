import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import willDestroy from "@ember/render-modifiers/modifiers/will-destroy";
import { service } from "@ember/service";
import Post from "discourse/components/post";
import PostSmallAction from "discourse/components/post/small-action";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import RoomComments from "../lib/room-comments.js";
import VideoRoomFlagModal from "./video-room-flag-modal.gjs";

/**
 * 评论区：一条回复一张核心的帖子卡片。
 *
 * 视频页的「评论」tab 与沉浸页的评论面板都用这一份，所以两边看到的内容、
 * 能做的事完全一致：点赞、引用、编辑、删除、举报、看历史都由核心卡片自己提供。
 * 首楼不在这里显示——评论区只列回复。
 */
export default class VideoRoomComments extends Component {
  @service modal;
  @service currentUser;
  @service appEvents;
  // 下面四个不是在模板里直接用的：RoomComments（lib/room-comments.js）通过
  // component.store / .site / .dialog / .composer 访问它们。
  // 不注入的话 this.store 是 undefined，didInsert 里一碰就抛，
  // 整块 vrc 不渲染，表现就是「面板打开了但里面是空的」。
  // eslint-disable-next-line discourse/no-unused-services -- 见上，RoomComments 间接使用
  @service store;
  // eslint-disable-next-line discourse/no-unused-services
  @service site;
  // eslint-disable-next-line discourse/no-unused-services
  @service dialog;
  // eslint-disable-next-line discourse/no-unused-services
  @service composer;

  // 这四个是模板要读的状态，只由 RoomComments 改（component.commentsLoading = …）。
  // 不加 @tracked 的话改完也不重渲染，界面永远停在「加载中」或空列表。
  // 静态检查看不到跨文件的赋值，所以逐个说明为什么是必要的。
  // eslint-disable-next-line discourse/no-unnecessary-tracked -- RoomComments#load 会改它
  @tracked commentsTopic = null;
  // eslint-disable-next-line discourse/no-unnecessary-tracked -- RoomComments#load 会改它
  @tracked commentsLoading = true;
  // eslint-disable-next-line discourse/no-unnecessary-tracked -- RoomComments#load 会改它
  @tracked commentsError = null;
  // eslint-disable-next-line discourse/no-unnecessary-tracked -- RoomComments#showMore 会改它
  @tracked renderLimit = 8;

  comments = null;

  constructor(owner, args) {
    super(owner, args);
    this.comments = new RoomComments(this);
    this.comments.watchComposer();
  }

  get commentsTopicId() {
    return this.args.topicId;
  }

  get commentsSlug() {
    return this.args.slug || "";
  }

  get tuples() {
    return this.comments.tuples;
  }

  get replyCount() {
    return this.comments ? this.comments.replyCount : 0;
  }

  get canCreatePost() {
    return this.comments.canCreatePost;
  }

  get hasMore() {
    return this.comments.hasMore;
  }

  reportCount() {
    if (this.args.onCount) {
      this.args.onCount(this.replyCount);
    }
  }

  i18n(key) {
    return i18n(key);
  }

  @action
  load(element) {
    this.element = element;
    this.appEvents.on("post:created", this, this.handlePostCreated);
    this.comments.watchRouting();
    this.comments.load().then(() => this.reportCount());
  }

  @action
  teardown() {
    this.appEvents.off("post:created", this, this.handlePostCreated);
    if (this.comments) {
      this.comments.unwatchRouting();
      this.comments.unwatchComposer();
    }
    this.comments = null;
  }

  // 编辑器保存成功时核心会发 post:created；收到就把这一帖的回复重新拉一遍，
  // 新回复立刻出现在列表里（只靠 composeState 观察不到「已保存」这个时机）。
  handlePostCreated(post) {
    if (!this.comments || !post) {
      return;
    }
    if (
      post.topic_id &&
      this.commentsTopicId &&
      post.topic_id !== this.commentsTopicId
    ) {
      return;
    }
    this.comments.reload().then(() => this.reportCount());
  }

  @action
  showMore() {
    this.comments.showMore();
  }

  @action
  reply() {
    if (!this.currentUser) {
      this.args.openLogin
        ? this.args.openLogin()
        : window.location.assign("/login");
      return;
    }
    return this.comments.replyToTopic();
  }

  @action
  replyToPost(post) {
    return this.comments.replyToPost(post);
  }

  @action
  editPost(post) {
    return this.comments.editPost(post);
  }

  @action
  deletePost(post) {
    return this.comments.deletePost(post);
  }

  @action
  recoverPost(post) {
    return this.comments.recoverPost(post);
  }

  // 举报与历史直接在组件里开弹窗：从普通 JS 类里调 modal.show 会让
  // in-element 的记账错位（Ember 抛 lastNode 为 null，弹窗根本不出现）。
  @action
  showFlags(post) {
    if (!post) {
      return;
    }
    this.modal.show(VideoRoomFlagModal, {
      model: {
        post,
        onFlagged: () => this.comments && this.comments.reload(),
      },
    });
  }

  // 版本历史：核心的历史弹窗和举报弹窗走同一条 in-element 路径，在这一页同样打不开。
  // 不在评论区里重画历史，直接回帖子页让人看核心自己那一份。
  @action
  showHistory(post) {
    if (!post) {
      return;
    }
    this.openFull();
  }

  @action
  toggleWiki(post) {
    return this.comments.toggleWiki(post);
  }

  @action
  togglePostType(post) {
    return this.comments.togglePostType(post);
  }

  @action
  lockPost(post) {
    return this.comments.lockPost(post);
  }

  @action
  unlockPost(post) {
    return this.comments.unlockPost(post);
  }

  @action
  rebakePost(post) {
    return this.comments.rebakePost(post);
  }

  @action
  unhidePost(post) {
    return this.comments.unhidePost(post);
  }

  @action
  expandHidden(post) {
    return this.comments.expandHidden(post);
  }

  @action
  noop() {}

  @action
  openFull() {
    this.args.openTopic && this.args.openTopic();
  }

  <template>
    <div class="vrc" {{didInsert this.load}} {{willDestroy this.teardown}}>
      {{#if this.commentsLoading}}
        <div class="vrc__state">{{i18n "video_room.comments_loading"}}</div>
      {{else if this.commentsError}}
        <div class="vrc__state">{{i18n "video_room.comments_failed"}}</div>
      {{else if this.tuples.length}}
        <div class="vrc__list post-stream">
          {{#each this.tuples key="post.id" as |tuple|}}
            <div class="vrc__post" data-post-number={{tuple.post.post_number}}>
              {{#let
                (if tuple.post.isSmallAction PostSmallAction Post)
                as |PostComponent|
              }}
                <PostComponent
                  @cancelFilter={{this.noop}}
                  @canCreatePost={{this.canCreatePost}}
                  @changeNotice={{this.noop}}
                  @changePostOwner={{this.noop}}
                  @deletePost={{fn this.deletePost tuple.post}}
                  @editPost={{fn this.editPost tuple.post}}
                  @expandHidden={{fn this.expandHidden tuple.post}}
                  @grantBadge={{this.noop}}
                  @lockPost={{fn this.lockPost tuple.post}}
                  @nextPost={{tuple.nextPost}}
                  @permanentlyDeletePost={{this.noop}}
                  @post={{tuple.post}}
                  @prevPost={{tuple.prevPost}}
                  @rebakePost={{fn this.rebakePost tuple.post}}
                  @recoverPost={{fn this.recoverPost tuple.post}}
                  {{! 核心的帖子卡片把每个回调按「这一条帖子」绑定（fn … post），
                      直接传函数会让按钮拿到 undefined，表现就是点了没反应。 }}
                  @replyToPost={{fn this.replyToPost tuple.post}}
                  @selectBelow={{this.noop}}
                  @selectReplies={{this.noop}}
                  @showFlags={{fn this.showFlags tuple.post}}
                  @showHistory={{fn this.showHistory tuple.post}}
                  @showInvite={{this.openFull}}
                  @showLogin={{this.openFull}}
                  @showPagePublish={{this.openFull}}
                  @showRawEmail={{this.openFull}}
                  @showReadIndicator={{false}}
                  @togglePostType={{fn this.togglePostType tuple.post}}
                  @toggleWiki={{fn this.toggleWiki tuple.post}}
                  @unhidePost={{fn this.unhidePost tuple.post}}
                  @unlockPost={{fn this.unlockPost tuple.post}}
                  @updateTopicPageQueryParams={{this.noop}}
                />
              {{/let}}
            </div>
          {{/each}}
        </div>

        {{#if this.hasMore}}
          <button class="vrc__more" type="button" {{on "click" this.showMore}}>
            {{i18n "video_room.comments_more"}}
          </button>
        {{/if}}
      {{else}}
        <div class="vrc__state">{{i18n "video_room.no_comment"}}</div>
      {{/if}}

      {{! 回复按钮一律显示（未登录也看得见），未登录点它走登录页，
          不要整块不出现——那样看着像评论区坏了。 }}
      <div class="vrc__footer">
        <button
          class="btn btn-primary vrc__reply"
          type="button"
          {{on "click" this.reply}}
        >
          {{dIcon "reply"}}
          <span>{{i18n "js.composer.reply"}}</span>
        </button>
      </div>
    </div>
  </template>
}
