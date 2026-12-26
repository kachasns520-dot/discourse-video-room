import Component from "@glimmer/component";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { i18n } from "discourse-i18n";

/**
 * 动作排里的「沉浸」入口（走官方 post-menu-buttons DAG，不插 DOM）。
 *
 * 只在视频分类的首楼出现。跳到哪里由设备决定（与站内两条入口的分工一致）：
 *   PC      → /video-room          桌面双栏播放页
 *   手机/平板 → /video-room/immersive  整屏沉浸页
 *
 * 用 capabilities 判设备，不用窗口宽度：官方在 <html> 上挂
 * discourse-touch / discourse-no-touch（instance-initializers/sniff-capabilities.js），
 * 而 site.mobileView 已废弃。按宽度判会让手机横屏（1280×577）被当成 PC。
 */
export default class VideoRoomImmersiveButton extends Component {
  @service siteSettings;
  @service router;
  @service capabilities;

  get topic() {
    return this.args.post?.topic;
  }

  get show() {
    // 这个按钮每条回复都会渲染一次，只给首楼
    if (this.args.post?.post_number !== 1) {
      return false;
    }
    if (!this.siteSettings.video_room_enabled) {
      return false;
    }
    const topic = this.topic;
    if (!topic) {
      return false;
    }
    const configured = Number(this.siteSettings.video_room_category);
    const categoryId = Number(topic.category?.id || topic.category_id);
    return !!configured && configured === categoryId;
  }

  // 手机上叫「沉浸式」，PC 上它进的是整屏播放页，不是沉浸式。
  get label() {
    return this.capabilities.touch
      ? i18n("video_room.open_immersive")
      : i18n("video_room.open_room");
  }

  get routeName() {
    return this.capabilities.touch ? "video-room-immersive" : "video-room";
  }

  get href() {
    return `/${this.routeName === "video-room" ? "video-room" : "video-room/immersive"}?topic=${this.topic?.id}`;
  }

  // 带上「当前正在看的那一集」：集数只有播放器知道（它写在 .kpv[data-video-index] 上），
  // 而那是运行时变化的，getter 不会跟着重算，所以点击时现读一次再跳。
  @action
  open(event) {
    event?.preventDefault?.();
    const el = document.querySelector(".kpv[data-video-index]");
    const index = Number(el?.dataset?.videoIndex) || 0;
    const queryParams = { topic: this.topic?.id };
    if (index > 0) {
      queryParams.v = index;
    }
    this.router.transitionTo(this.routeName, { queryParams });
  }

  <template>
    {{#if this.show}}
      <a
        class="btn btn-flat video-room-immersive-btn"
        href={{this.href}}
        title={{this.label}}
        {{on "click" this.open}}
      >
        <span class="d-button-label">{{this.label}}</span>
      </a>
    {{/if}}
  </template>
}
