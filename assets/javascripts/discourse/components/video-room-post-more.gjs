import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import { service } from "@ember/service";
import { i18n } from "discourse-i18n";

/**
 * 视频帖首楼正文的「展开 / 收起」。
 *
 * 挂在官方 outlet（post-content-cooked-html 的 __after 子口）上，不自己插 DOM。
 * 收起多少行读站点设置 video_room_post_expand_lines（默认 8 行）。
 */
export default class VideoRoomPostMore extends Component {
  static shouldRender(args) {
    return (args.post || args.outletArgs?.post)?.post_number === 1;
  }

  @service siteSettings;

  @tracked expanded = false;

  @tracked overflow = false;

  cooked = null;

  get post() {
    return this.args.post || this.args.outletArgs?.post;
  }

  get lines() {
    const value = Number(this.siteSettings.video_room_post_expand_lines);
    return Number.isFinite(value) && value > 0 ? value : 8;
  }

  get inVideoCategory() {
    if (!this.siteSettings.video_room_enabled) {
      return false;
    }
    const configured = Number(this.siteSettings.video_room_category);
    const topic = this.post?.topic;
    const categoryId = Number(topic?.categoryId ?? topic?.category_id);
    return !!configured && configured === categoryId;
  }

  @action
  setup(element) {
    const cooked = element
      ?.closest(".post__contents")
      ?.querySelector(".cooked");
    if (
      !cooked ||
      !cooked.classList.contains("cooked") ||
      !this.inVideoCategory
    ) {
      return;
    }
    this.cooked = cooked;
    // 先按设置的行数收起再量；没超出就放开，按钮也不出现
    this.#clamp(cooked, true);
    this.overflow = cooked.scrollHeight > cooked.clientHeight + 4;
    if (!this.overflow) {
      this.#clamp(cooked, false);
    }
  }

  @action
  toggle() {
    this.expanded = !this.expanded;
    this.#clamp(this.cooked, !this.expanded);
  }

  #clamp(cooked, clamped) {
    if (!cooked) {
      return;
    }
    cooked.classList.toggle("kpv-post-clamped", clamped);
    cooked.style.maxHeight = clamped ? `${this.lines * 1.6}em` : "";
  }

  <template>
    <div class="kpv-post-more-wrap" {{didInsert this.setup}}>
      <button
        class="kpv-post-more"
        hidden={{not this.overflow}}
        type="button"
        {{on "click" this.toggle}}
      >
        {{i18n (if this.expanded "video_room.collapse" "video_room.expand")}}
      </button>
    </div>
  </template>
}
