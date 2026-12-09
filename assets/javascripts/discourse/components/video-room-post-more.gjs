import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import { i18n } from "discourse-i18n";

/**
 * 视频帖首楼正文的「展开 / 收起」。
 *
 * 挂在官方 outlet（post-content-cooked-html 的 __after 子口）上，不自己插 DOM：
 * 这个位置就在 .cooked 后面，正文是同一个容器里的 .cooked。
 * 只有视频分类的首楼、正文超过 8 行时才出现按钮。
 */
export default class VideoRoomPostMore extends Component {
  @service siteSettings;

  @tracked expanded = false;
  @tracked overflow = false;

  cooked = null;

  static shouldRender(args) {
    return (args.post || args.outletArgs?.post)?.post_number === 1;
  }

  get post() {
    return this.args.post || this.args.outletArgs?.post;
  }

  get inVideoCategory() {
    const configured = Number(this.siteSettings.video_room_category);
    const topic = this.post?.topic;
    const categoryId = Number(topic?.categoryId ?? topic?.category_id);
    return !!configured && configured === categoryId;
  }

  @action
  setup(element) {
    const cooked = element?.closest(".post__contents")?.querySelector(".cooked");
    if (
      !cooked ||
      !cooked.classList.contains("cooked") ||
      !this.inVideoCategory
    ) {
      return;
    }
    this.cooked = cooked;
    // 先按 CSS 收起再量；没超出就把 class 撤掉，按钮也不出现
    cooked.classList.add("kpv-post-clamped");
    this.overflow = cooked.scrollHeight > cooked.clientHeight + 4;
    if (!this.overflow) {
      cooked.classList.remove("kpv-post-clamped");
    }
  }

  @action
  toggle() {
    this.expanded = !this.expanded;
    this.cooked?.classList.toggle("kpv-post-clamped", !this.expanded);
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
