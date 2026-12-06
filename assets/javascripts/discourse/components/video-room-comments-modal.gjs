/* eslint-disable ember/no-observers -- composer.composeState 是核心 Composer 的 classic 属性，没有可订阅的 tracked 版本 */
import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import { addObserver, removeObserver } from "@ember/object/observers";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import willDestroy from "@ember/render-modifiers/modifiers/will-destroy";
import { service } from "@ember/service";
import Composer from "discourse/models/composer";
import DModal from "discourse/ui-kit/d-modal";
import { i18n } from "discourse-i18n";
import VideoRoomComments from "./video-room-comments.gjs";

/**
 * 评论区面板（沉浸页用）。
 *
 * 就是一个壳：标题给回复条数，内容交给 VideoRoomComments（核心帖子卡片）。
 * 回复编辑器打开时面板自己也「hidden」：面板不吃键盘、Esc 只关编辑器，
 * 和核心在话题页上的处理一致。要走远路的动作（在帖子里打开），关掉面板再跳转。
 */
export default class VideoRoomCommentsModal extends Component {
  @service router;
  @service composer;

  @tracked composerOpen = false;
  @tracked replyCount = 0;

  syncComposerState = () => {
    const state = this.composer.model && this.composer.model.composeState;
    this.composerOpen =
      !!state && state !== Composer.CLOSED && state !== Composer.DRAFT;
  };

  get topicId() {
    return this.args.model?.topicId;
  }

  get slug() {
    return this.args.model?.slug || "";
  }

  get title() {
    return i18n("video_room.comments_title") + " " + this.replyCount;
  }

  @action
  setCount(count) {
    this.replyCount = count || 0;
  }

  @action
  setup() {
    addObserver(this.composer, "model.composeState", this.syncComposerState);
    this.syncComposerState();
  }

  @action
  teardown() {
    removeObserver(this.composer, "model.composeState", this.syncComposerState);
  }

  @action
  openTopic() {
    const path = this.slug
      ? "/t/" + this.slug + "/" + this.topicId
      : "/t/" + this.topicId;
    this.args.closeModal && this.args.closeModal();
    this.router.transitionTo(path);
  }

  <template>
    <DModal
      class="video-room-comments-modal"
      @autofocus={{false}}
      @bodyClass="video-room-comments-modal__body"
      @closeModal={{@closeModal}}
      @hidden={{this.composerOpen}}
      @title={{this.title}}
      {{didInsert this.setup}}
      {{willDestroy this.teardown}}
    >
      <:body>
        {{#if this.topicId}}
          <VideoRoomComments
            @onCount={{this.setCount}}
            @openTopic={{this.openTopic}}
            @slug={{this.slug}}
            @topicId={{this.topicId}}
          />
        {{/if}}
      </:body>
    </DModal>
  </template>
}
