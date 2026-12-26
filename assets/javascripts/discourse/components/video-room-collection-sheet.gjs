/* eslint-disable ember/template-no-invalid-interactive -- 点击关闭遮罩：它是整块画面的命中区，不是按钮；role=button 会让读屏把面板外的整片区域读成按钮，比禁用本条规则更糟。*/
import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { trustHTML } from "@ember/template";
import { modifier } from "ember-modifier";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import { createPullToDismiss } from "../lib/pull-to-dismiss.js";

/**
 * 合集抽屉：这一帖里每一集的切换。
 *
 * 从沉浸页里拆出来的原因：这段模板只依赖 items 一个值，
 * 留在主组件里每次滑屏 / 弹幕刷新都会跟着重算，而这些重算对抽屉毫无意义。
 *
 * 下拉关闭与详情面板共用同一个手势模块（pull-to-dismiss.js）：
 * 同一站里两个抽屉必须是一套手感，不能一个 80px 一个 120px。
 */
export default class VideoRoomCollectionSheet extends Component {
  // 跟手位移（px）。0 表示没在拖。
  @tracked dragY = 0;

  pullToDismiss = createPullToDismiss({
    // 列表本身是滚动容器：判「是否在顶部」要看它，不是看外层
    scrollerSelector: ".vr-immersive__episode-list",
    onOffset: (value) => {
      this.dragY = value;
    },
    onClose: () => this.args.onClose?.(),
  });

  sheetModifier = modifier((element) => {
    const disposePull = this.pullToDismiss.mount(element);
    return () => disposePull();
  });

  get dragStyle() {
    if (!this.dragY) {
      return null;
    }
    return trustHTML(
      `transform: translateY(${this.dragY}px); transition: none;`
    );
  }

  <template>
    <div
      class="vr-immersive__mask"
      role="presentation"
      {{on "click" @onClose}}
    ></div>
    <div
      class="vr-immersive__sheet vr-immersive__sheet--list"
      style={{this.dragStyle}}
      {{this.sheetModifier}}
    >
      <header class="vr-immersive__sheet-head">
        <span>{{i18n "video_room.tab_collection"}}</span>
        <button
          aria-label={{i18n "video_room.collapse"}}
          type="button"
          {{on "click" @onClose}}
        >
          {{dIcon "xmark"}}
        </button>
      </header>
      <div class="vr-immersive__episode-list">
        {{#each @items as |item|}}
          <button
            class="vr-immersive__episode-row {{if item.active 'is-active'}}"
            type="button"
            {{on "click" (fn @onSelect item.index)}}
          >
            <span
              class="vr-immersive__episode-cover
                {{unless item.cover 'is-empty'}}"
            >
              {{#if item.cover}}
                <img
                  alt=""
                  decoding="async"
                  loading="lazy"
                  src={{item.cover}}
                />
              {{else}}
                {{dIcon "play"}}
              {{/if}}
            </span>
            <span class="vr-immersive__episode-text">
              <span class="vr-immersive__episode-title">{{item.title}}</span>
              <span class="vr-immersive__episode-meta">
                {{i18n "video_room.episode"}}
                {{item.no}}
                ·
                {{item.platform}}
              </span>
            </span>
          </button>
        {{/each}}
      </div>
    </div>
  </template>
}
