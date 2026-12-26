import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

/**
 * 点某条弹幕弹出来的动作菜单（举报 / 删除）。
 *
 * 拆出来的原因：它是一块独立的小浮层（带二级子菜单），
 * 状态只有「现在哪一级」，与主组件的滑屏、弹幕流完全无关。
 * 留在主组件里，每次滑屏 / 每条弹幕到达都要跟着重算这一块。
 *
 * 位置由调用方算好传进来（它要量舞台与弹幕的 rect），这里只负责画。
 */
export default class VideoRoomDanmakuMenu extends Component {
  // 二级菜单：null = 一级动作，report = 选原因，delete = 确认删除
  @tracked submenu = null;

  get timeText() {
    const ms = Number(this.args.row?.at_ms) || 0;
    const total = Math.max(0, Math.round(ms / 1000));
    return Math.floor(total / 60) + ":" + String(total % 60).padStart(2, "0");
  }

  @action
  showReport() {
    this.submenu = "report";
  }

  @action
  showDelete() {
    this.submenu = "delete";
  }

  @action
  back() {
    this.submenu = null;
  }

  @action
  close() {
    this.submenu = null;
    this.args.onClose?.();
  }

  @action
  report(event) {
    this.args.onReport?.(event?.target?.dataset?.value || "");
  }

  @action
  remove() {
    this.args.onDelete?.();
  }

  @action
  block() {
    this.args.onBlock?.(this.args.row);
  }

  <template>
    <div class="vr-immersive__dm-menu" role="dialog" style={{@style}}>
      <div class="vr-immersive__dm-head">
        <span>{{dIcon "user"}}{{@row.username}}</span>
        <span class="vr-immersive__dm-time">{{this.timeText}}</span>
      </div>
      <p class="vr-immersive__dm-text">{{@row.body}}</p>

      {{#if (eq this.submenu "report")}}
        <div class="vr-immersive__dm-sub">
          <span class="vr-immersive__dm-hint">{{i18n
              "video_room.flag_reason"
            }}</span>
          <div class="vr-immersive__dm-chips">
            {{#each @reasons as |reason|}}
              <button
                class="vr-immersive__dm-chip"
                data-value={{reason.value}}
                type="button"
                {{on "click" this.report}}
              >
                {{reason.label}}
              </button>
            {{/each}}
          </div>
        </div>
      {{else if (eq this.submenu "delete")}}
        <div class="vr-immersive__dm-sub">
          <span class="vr-immersive__dm-hint">{{i18n
              "video_room.delete_confirm"
            }}</span>
          <div class="vr-immersive__dm-chips">
            <button
              class="vr-immersive__dm-chip is-danger"
              type="button"
              {{on "click" this.remove}}
            >{{i18n "video_room.delete_yes"}}</button>
            <button
              class="vr-immersive__dm-chip"
              type="button"
              {{on "click" this.back}}
            >{{i18n "video_room.cancel"}}</button>
          </div>
        </div>
      {{else}}
        <div class="vr-immersive__dm-actions">
          <button
            class="vr-immersive__dm-action"
            type="button"
            {{on "click" this.showReport}}
          >
            {{dIcon "flag"}}<span>{{i18n "video_room.report"}}</span>
          </button>
          {{#if @row.can_delete}}
            <button
              class="vr-immersive__dm-action is-danger"
              type="button"
              {{on "click" this.showDelete}}
            >
              {{dIcon "trash-can"}}<span>{{i18n "video_room.remove"}}</span>
            </button>
          {{/if}}
          {{#if @row.username}}
            <button
              class="vr-immersive__dm-action"
              type="button"
              {{on "click" this.block}}
            >
              {{dIcon "ban"}}<span>{{i18n "video_room.block_user"}}</span>
            </button>
          {{/if}}
          <button
            class="vr-immersive__dm-action"
            type="button"
            {{on "click" this.close}}
          >
            {{dIcon "xmark"}}<span>{{i18n "video_room.cancel"}}</span>
          </button>
        </div>
      {{/if}}
    </div>
  </template>
}
