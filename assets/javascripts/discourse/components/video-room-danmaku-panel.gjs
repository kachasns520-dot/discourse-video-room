/* eslint-disable ember/template-no-invalid-interactive -- 发送面板的遮罩是「点外面收起」的命中区，不是按钮。*/
import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { trustHTML } from "@ember/template";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import VideoRoomDanmakuList from "./video-room-danmaku-list.gjs";

function safeColor(value) {
  const color = String(value || "").toLowerCase();
  return /^#[0-9a-f]{6}$/.test(color) ? color : "#ffffff";
}

/**
 * 手机沉浸页的弹幕面板：发弹幕（形态 / 颜色 / 输入）在上，弹幕列表在下。
 *
 * 从主组件拆出来的原因：这一块只服务「面板开着」的那段时间，
 * 而它的状态（草稿、选中颜色、是否聚焦）每敲一个字都会变。
 * 留在主组件里，每敲一个字都会让整条 20 多屏的轨道跟着重渲染一遍。
 *
 * 业务状态（draft / style / color / 发送 / 偏好）仍由调用方持有：
 * 这里只画，动作全部往上转，避免出现两份真相。
 */
export default class VideoRoomDanmakuPanel extends Component {
  @tracked showSettings = false;

  get colorStyle() {
    return trustHTML(`background-color: ${safeColor(this.args.color)}`);
  }

  get fontOptions() {
    return [
      { value: "small", label: i18n("video_room.font_small") },
      { value: "medium", label: i18n("video_room.font_medium") },
      { value: "large", label: i18n("video_room.font_large") },
    ];
  }

  get areaOptions() {
    return [
      { value: 0.25, label: i18n("video_room.area_quarter") },
      { value: 0.5, label: i18n("video_room.area_half") },
      { value: 0.75, label: i18n("video_room.area_three") },
      { value: 1, label: i18n("video_room.area_full") },
    ];
  }

  swatchStyle(value) {
    return trustHTML(`background-color: ${safeColor(value)}`);
  }

  @action
  toggleSettings() {
    this.showSettings = !this.showSettings;
  }

  @action
  toggleType(name) {
    this.args.onToggleType?.(name);
  }

  <template>
    <div
      class="vr-immersive__mask --clear"
      role="presentation"
      {{on "click" @onClose}}
    ></div>
    <form class="vr-immersive__dm-panel" {{on "submit" @onSubmit}}>
      <header class="vr-immersive__dm-panel-head">
        <div class="vr-immersive__dm-panel-titles">
          <span class="vr-immersive__dm-panel-title">{{i18n
              "video_room.danmaku"
            }}</span>
          <span class="vr-immersive__dm-panel-count">{{@count}}</span>
          <button
            class="vr-immersive__dm-toggle {{if @danmakuOn 'is-on'}}"
            type="button"
            {{on "click" @onToggleDanmaku}}
          >
            {{i18n
              (if
                @danmakuOn
                "video_room.danmaku_switch_on"
                "video_room.danmaku_switch_off"
              )
            }}
          </button>
        </div>
        <button
          aria-label={{i18n "video_room.danmaku_more"}}
          class="vr-immersive__dm-close {{if this.showSettings 'is-on'}}"
          title={{i18n "video_room.danmaku_more"}}
          type="button"
          {{on "click" this.toggleSettings}}
        >
          {{dIcon "gear"}}
        </button>
        <button
          aria-label={{i18n "video_room.collapse"}}
          class="vr-immersive__dm-close"
          type="button"
          {{on "click" @onClose}}
        >
          {{dIcon "xmark"}}
        </button>
      </header>

      <div class="vr-immersive__dm-compose">
        <div class="vr-immersive__dm-field">
          <span class="vr-immersive__dm-label">{{i18n
              "video_room.danmaku_style"
            }}</span>
          <div class="vr-immersive__styles">
            {{#each @styleOptions as |item|}}
              <button
                class="vr-immersive__chip
                  {{if (eq item.value @style) 'is-active'}}"
                type="button"
                {{on "click" (fn @onPickStyle item.value)}}
              >
                {{item.label}}
              </button>
            {{/each}}
          </div>
        </div>

        {{#if @canColor}}
          <div class="vr-immersive__dm-field">
            <span class="vr-immersive__dm-label">{{i18n
                "video_room.danmaku_color"
              }}</span>
            <div class="vr-immersive__dm-field vr-immersive__colors">
              {{#each @palette as |value|}}
                <button
                  class="vr-immersive__swatch
                    {{if (eq value @color) 'is-active'}}"
                  style={{this.swatchStyle value}}
                  title={{value}}
                  type="button"
                  {{on "click" (fn @onPickColor value)}}
                ></button>
              {{/each}}
            </div>
          </div>
        {{/if}}

        <div class="vr-immersive__input-row {{if @inputFocused 'is-focused'}}">
          <span
            class="vr-immersive__input-dot"
            style={{this.colorStyle}}
          ></span>
          <input
            class="vr-immersive__input"
            disabled={{not @canSend}}
            maxlength={{@maxLength}}
            placeholder={{i18n "video_room.danmaku_placeholder"}}
            type="text"
            value={{@draft}}
            {{on "blur" @onBlur}}
            {{on "focus" @onFocus}}
            {{on "input" @onInput}}
          />
          <button
            class="vr-immersive__send"
            disabled={{not @canSubmit}}
            type="submit"
          >
            {{i18n "video_room.send"}}
          </button>
        </div>
      </div>

      {{#if this.showSettings}}
        <div class="vr-immersive__dm-settings">
          <div class="vr-immersive__dm-field">
            <span class="vr-immersive__dm-label">{{i18n
                "video_room.font"
              }}</span>
            <div class="vr-immersive__styles">
              {{#each this.fontOptions as |item|}}
                <button
                  class="vr-immersive__chip
                    {{if (eq item.value @font) 'is-active'}}"
                  type="button"
                  {{on "click" (fn @onPickFont item.value)}}
                >
                  {{item.label}}
                </button>
              {{/each}}
            </div>
          </div>

          <div class="vr-immersive__dm-field">
            <span class="vr-immersive__dm-label">{{i18n
                "video_room.opacity"
              }}</span>
            <input
              class="vr-immersive__slider"
              max="100"
              min="20"
              type="range"
              value={{@opacity}}
              {{on "input" @onSetOpacity}}
            />
            <span class="vr-immersive__dm-value">{{@opacity}}%</span>
          </div>

          <div class="vr-immersive__dm-field">
            <span class="vr-immersive__dm-label">{{i18n
                "video_room.speed"
              }}</span>
            <input
              class="vr-immersive__slider"
              max="200"
              min="50"
              type="range"
              value={{@speed}}
              {{on "input" @onSetSpeed}}
            />
            <span class="vr-immersive__dm-value">{{@speed}}%</span>
          </div>

          <div class="vr-immersive__dm-field">
            <span class="vr-immersive__dm-label">{{i18n
                "video_room.area"
              }}</span>
            <div class="vr-immersive__styles">
              {{#each this.areaOptions as |item|}}
                <button
                  class="vr-immersive__chip
                    {{if (eq item.value @area) 'is-active'}}"
                  type="button"
                  {{on "click" (fn @onPickArea item.value)}}
                >
                  {{item.label}}
                </button>
              {{/each}}
            </div>
          </div>

          <div class="vr-immersive__dm-field">
            <span class="vr-immersive__dm-label">{{i18n
                "video_room.filter_title"
              }}</span>
            <div class="vr-immersive__styles">
              <button
                class="vr-immersive__chip {{if @showScroll 'is-active'}}"
                type="button"
                {{on "click" (fn this.toggleType "showScroll")}}
              >{{i18n "video_room.filter_scroll"}}</button>
              <button
                class="vr-immersive__chip {{if @showTop 'is-active'}}"
                type="button"
                {{on "click" (fn this.toggleType "showTop")}}
              >{{i18n "video_room.filter_top"}}</button>
              <button
                class="vr-immersive__chip {{if @showBottom 'is-active'}}"
                type="button"
                {{on "click" (fn this.toggleType "showBottom")}}
              >{{i18n "video_room.filter_bottom"}}</button>
              <button
                class="vr-immersive__chip {{if @showColor 'is-active'}}"
                type="button"
                {{on "click" (fn this.toggleType "showColor")}}
              >{{i18n "video_room.filter_color"}}</button>
            </div>
          </div>

          <div class="vr-immersive__dm-field">
            <input
              class="vr-immersive__input"
              placeholder={{i18n "video_room.filter_keyword"}}
              type="text"
              value={{@keyword}}
              {{on "input" @onKeywordInput}}
            />
          </div>
        </div>
      {{/if}}

      <VideoRoomDanmakuList
        @baseUrl={{@baseUrl}}
        @getCurrentMs={{@getCurrentMs}}
        @onChanged={{@onChanged}}
        @onSeek={{@onSeek}}
        @open={{true}}
        @registerControls={{@registerControls}}
        @session={{@session}}
      />
    </form>
  </template>
}
