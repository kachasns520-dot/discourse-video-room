/* eslint-disable ember/template-no-invalid-interactive -- 点击关闭遮罩：它是整块画面的命中区，不是按钮；role=button 会让读屏把面板外的整片区域读成按钮，比禁用本条规则更糟。*/
import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import { trustHTML } from "@ember/template";
import { modifier } from "ember-modifier";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import { createPullToDismiss } from "../lib/pull-to-dismiss.js";

/**
 * 沉浸页的「视频详情」抽屉：说明 + 更多视频。
 *
 * 从主组件拆出来的原因：
 *   1. 它有自己的状态（说明展开、已画出的条数、下拉位移），
 *      这些状态每变一次都会让主组件整块重渲染（含 20 多屏的模板）；
 *   2. 下拉关闭的手势判定（scrollTop / 纯垂直 / 120px / 甩动速度）
 *      只服务这一块，放在主组件里和整屏换屏手势混在一起，最容易互相踩。
 *
 * 正文用「更多视频」那一份：服务端给的首楼完整 cooked，与视频内页主帖一致。
 */
export default class VideoRoomDetailSheet extends Component {
  @tracked expanded = false;
  @tracked descLong = false;
  @tracked shown = 10;
  // 跟手位移（px）。0 表示没在拖。
  @tracked dragY = 0;

  pullToDismiss = createPullToDismiss({
    scrollerSelector: ".vr-immersive__sheet-scroll",
    onOffset: (value) => {
      this.dragY = value;
    },
    onClose: () => this.args.onClose?.(),
  });

  // 面板挂载时一次性把「下拉关闭」和「滚到底再加载」两件事接上。
  //
  // 用 ember-modifier 而不是 {{on "touchmove"}}：Ember 的 on 修饰符挂的是
  // passive 监听，preventDefault 无效，真机上这段拖动会被浏览器当成页面滚动抢走。
  // modifier 的返回值是清理函数，面板销毁时自动摘监听，不用另写 willDestroy。
  sheetModifier = modifier((element) => {
    this.sheet = element;
    const disposePull = this.pullToDismiss.mount(element);
    const onScroll = () => this.onScroll();
    element.addEventListener("scroll", onScroll, { passive: true });

    return () => {
      element.removeEventListener("scroll", onScroll);
      disposePull();
      this.sheet = null;
    };
  });

  get dragStyle() {
    if (!this.dragY) {
      return null;
    }
    return trustHTML(
      `transform: translateY(${this.dragY}px); transition: none;`
    );
  }

  // 「更多视频」只画前 N 条：分类可能有几十屏，一次铺开就是几十张封面。
  get items() {
    return (this.args.items || []).slice(0, this.shown);
  }

  get remaining() {
    return Math.max(0, (this.args.items || []).length - this.shown);
  }

  get body() {
    const raw = this.args.body;
    return raw ? trustHTML(raw) : null;
  }

  @action
  onScroll() {
    const element = this.sheet;
    if (!element || this.remaining <= 0) {
      return;
    }
    // 快滚到底时再放下一批，用户不会撞到「已到底」还看不到东西
    if (
      element.scrollTop + element.clientHeight >=
      element.scrollHeight - 240
    ) {
      this.shown += 10;
    }
  }

  @action
  toggleExpand() {
    this.expanded = !this.expanded;
  }

  @action
  measureDesc(element) {
    this.descLong = element.scrollHeight > element.clientHeight + 2;
  }

  <template>
    <div
      class="vr-immersive__mask"
      role="presentation"
      {{on "click" @onClose}}
    ></div>
    <div
      class="vr-immersive__sheet vr-immersive__sheet--detail"
      style={{this.dragStyle}}
      {{this.sheetModifier}}
    >
      <div class="vr-immersive__sheet-scroll">
        <header class="vr-immersive__sheet-head">
          <span>{{i18n "video_room.detail"}}</span>
          <button
            aria-label={{i18n "video_room.collapse"}}
            type="button"
            {{on "click" @onClose}}
          >
            {{dIcon "xmark"}}
          </button>
        </header>

        <p class="vr-immersive__detail-title">{{@title}}</p>

        {{#if this.body}}
          <div
            class="vr-immersive__detail-body {{if this.expanded 'is-expanded'}}"
            {{didInsert this.measureDesc}}
          >{{this.body}}</div>
          {{#if this.descLong}}
            <button
              class="vr-immersive__detail-more"
              type="button"
              {{on "click" this.toggleExpand}}
            >
              {{i18n
                (if this.expanded "video_room.collapse" "video_room.expand")
              }}
            </button>
          {{/if}}
        {{/if}}

        <div class="vr-immersive__detail-meta">{{@meta}}</div>

        {{#if this.items.length}}
          <div class="vr-immersive__detail-section">
            <span class="vr-immersive__detail-label">{{i18n
                "video_room.more_videos"
              }}</span>
            <div class="vr-immersive__detail-rail">
              {{#each this.items as |item|}}
                <button
                  class="vr-immersive__detail-card"
                  type="button"
                  {{on "click" (fn @onSelect item.index)}}
                >
                  <span
                    class="vr-immersive__detail-cover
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
                  <span
                    class="vr-immersive__detail-item-title"
                  >{{item.title}}</span>
                </button>
              {{/each}}
            </div>
          </div>
        {{/if}}
      </div>
    </div>
  </template>
}
