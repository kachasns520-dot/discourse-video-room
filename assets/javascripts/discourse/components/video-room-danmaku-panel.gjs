/* eslint-disable ember/template-no-invalid-interactive -- 发送面板的遮罩是「点外面收起」的命中区，不是按钮。*/
import Component from "@glimmer/component";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { trustHTML } from "@ember/template";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import VideoRoomDanmakuList from "./video-room-danmaku-list.gjs";

/**
 * 手机沉浸页的弹幕面板：发弹幕（形态 / 颜色 / 输入）在上，弹幕列表在下。
 *
 * 从主组件拆出来的原因：这一块只服务「面板开着」的那段时间，
 * 而它的状态（草稿、选中颜色、是否聚焦）每敲一个字都会变。
 * 留在主组件里，每敲一个字都会让整条 20 多屏的轨道跟着重渲染一遍。
 *
 * 业务状态（draft / style / color / 发送）仍由调用方持有：
 * 这里只画，动作全部往上转，避免出现两份真相。
 */
export default class VideoRoomDanmakuPanel extends Component {
  // 色块与色点的背景色。样式值由组件算好（htmlSafe），
  // 不在模板里拼字符串 —— 这是 Discourse 的模板规范。
  get colorStyle() {
    return trustHTML(`background-color: ${this.args.color}`);
  }

  swatchStyle(value) {
    return trustHTML(`background-color: ${value}`);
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
      {{! 「定位到当前进度」从列表工具栏搬到这里：它原来独占 36px 一行，
          而这一行平时只有它一个按钮。放顶栏后省掉整行，列表多出 36px。 }}
      <button
        aria-label={{i18n "video_room.current_position"}}
        class="vr-immersive__dm-locate"
        title={{i18n "video_room.current_position"}}
        type="button"
        {{on "click" @onLocate}}
      >
        {{dIcon "crosshairs"}}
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

      <div
        class="vr-immersive__input-row {{if @inputFocused 'is-focused'}}"
      >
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
