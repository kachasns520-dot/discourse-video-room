import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import DModal from "discourse/ui-kit/d-modal";
import { i18n } from "discourse-i18n";

/**
 * 举报一条回复。
 *
 * 用核心那套分类（site.flagTypes 里 is_flag 的类型，按这一条帖子 can_act 过滤），
 * 提交走 /post_actions.json —— 和核心举报按钮打的是同一个接口，
 * 结果同样进 /review 队列。这一页上核心自带的举报弹窗渲染就崩（in-element 记账错位），
 * 所以这里给一个只做「选原因 + 提交」的等价弹窗，不重画管理动作那一套。
 */
export default class VideoRoomFlagModal extends Component {
  @service site;

  @tracked selected = null;
  @tracked message = "";
  @tracked submitting = false;
  @tracked errorText = null;

  get post() {
    return this.args.model?.post;
  }

  // 可用的举报种类：site 里声明 applies_to Post 且启用的那一批。
  // 「向某人发送消息」不是举报（label 里还带 @%{username} 占位），这里不列。
  // 这一页的帖子模型是精简加载的（actions_summary 里没有 can_act），
  // 所以不按 can_act 过滤，真正的权限由服务端在提交时判定。
  get flags() {
    return (this.site.flagTypes || []).filter(
      (type) =>
        type.name_key !== "notify_user" &&
        type.enabled !== false &&
        (!type.applies_to || type.applies_to.includes("Post"))
    );
  }

  get needsMessage() {
    return !!this.selected?.require_message;
  }

  get canSubmit() {
    if (!this.selected || this.submitting) {
      return false;
    }
    return this.needsMessage ? this.message.trim().length > 0 : true;
  }

  @action
  pick(flag) {
    this.selected = flag;
  }

  @action
  updateMessage(event) {
    this.message = event.target.value;
  }

  @action
  async submit(event) {
    event?.preventDefault?.();
    if (!this.canSubmit || !this.post) {
      return;
    }

    this.submitting = true;
    this.errorText = null;

    try {
      const data = {
        id: this.post.id,
        post_action_type_id: this.selected.id,
        flag_topic: false,
      };
      if (this.message.trim()) {
        data.message = this.message.trim();
      }
      await ajax("/post_actions.json", { type: "POST", data });
      this.args.model?.onFlagged?.(this.post);
      this.args.closeModal?.();
    } catch (error) {
      this.errorText = i18n("video_room.flag_failed");
      popupAjaxError(error);
    } finally {
      this.submitting = false;
    }
  }

  <template>
    <DModal
      class="video-room-flag-modal"
      @autofocus={{false}}
      @bodyClass="video-room-flag-modal__body"
      @closeModal={{@closeModal}}
      @title={{i18n "video_room.report"}}
    >
      <:body>
        <p class="video-room-flag-modal__hint">{{i18n
            "video_room.flag_hint"
          }}</p>

        <div class="video-room-flag-modal__reasons">
          {{#each this.flags as |flag|}}
            <button
              class="video-room-flag-modal__reason
                {{if (eq flag.id this.selected.id) 'is-selected'}}"
              data-id={{flag.id}}
              type="button"
              {{on "click" (fn this.pick flag)}}
            >
              {{if flag.name flag.name flag.name_key}}
            </button>
          {{else}}
            <p class="video-room-flag-modal__empty">{{i18n
                "video_room.flag_none"
              }}</p>
          {{/each}}
        </div>

        {{#if this.needsMessage}}
          <textarea
            class="video-room-flag-modal__message"
            placeholder={{i18n "video_room.flag_message"}}
            rows="3"
            value={{this.message}}
            {{on "input" this.updateMessage}}
          ></textarea>
        {{/if}}

        {{#if this.errorText}}
          <p class="video-room-flag-modal__error">{{this.errorText}}</p>
        {{/if}}
      </:body>

      <:footer>
        <button
          class="btn btn-primary video-room-flag-modal__submit"
          disabled={{not this.canSubmit}}
          type="button"
          {{on "click" this.submit}}
        >
          {{i18n "video_room.flag_submit"}}
        </button>
      </:footer>
    </DModal>
  </template>
}
