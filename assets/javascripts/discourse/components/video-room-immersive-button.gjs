import Component from "@glimmer/component";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

/**
 * 动作排里的「沉浸」入口（走官方 post-menu-buttons DAG，不插 DOM）。
 *
 * 只在视频分类的首楼出现；PC 与手机都有，点了进整屏沉浸页并从这一帖开始。
 */
export default class VideoRoomImmersiveButton extends Component {
  @service siteSettings;
  @service router;

  get topic() {
    return this.args.post?.topic;
  }

  get show() {
    // 这个按钮每条回复都会渲染一次，只给首楼
    if (this.args.post?.post_number !== 1) {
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

  get href() {
    return "/video-room/immersive?topic=" + this.topic?.id;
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
    this.router.transitionTo("video-room-immersive", { queryParams });
  }

  <template>
    {{#if this.show}}
      <a
        class="btn btn-flat video-room-immersive-btn"
        href={{this.href}}
        title={{i18n "video_room.open_immersive"}}
        {{on "click" this.open}}
      >
        {{dIcon "mobile-screen"}}
        <span class="d-button-label">{{i18n "video_room.open_immersive"}}</span>
      </a>
    {{/if}}
  </template>
}
