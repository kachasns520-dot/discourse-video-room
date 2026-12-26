import Component from "@glimmer/component";
import { service } from "@ember/service";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

/**
 * 帖子内页顶部的「沉浸式」入口。
 *
 * 只在视频房间读取的那个分类里、并且这一帖真的有视频时才出现，
 * 点一下进 /video-room/immersive 并从这一支开始。
 */
export default class VideoRoomImmersiveEntry extends Component {
  @service siteSettings;

  get topic() {
    return this.args.outletArgs?.model;
  }

  get categoryId() {
    return Number(this.topic?.category_id);
  }

  get inVideoCategory() {
    const configured = Number(this.siteSettings.video_room_category);
    return !!configured && this.categoryId === configured;
  }

  // 话题模型上帖子流是 postStream（camelCase）；直接读 post_stream 会一直是空的。
  get firstPost() {
    return (
      this.topic?.postStream?.posts?.[0] || this.topic?.post_stream?.posts?.[0]
    );
  }

  // 有视频才显示：站内占位块、直接写的 <video>、或平台的 onebox / B 站链接。
  get hasVideo() {
    const cooked = this.firstPost?.cooked || "";
    return (
      cooked.includes("video-placeholder-container") ||
      cooked.includes("<video") ||
      cooked.includes("youtube-onebox") ||
      cooked.includes("bilibili.com") ||
      cooked.includes("b23.tv")
    );
  }

  get visible() {
    return (
      !!this.siteSettings.video_room_enabled &&
      this.inVideoCategory &&
      this.hasVideo
    );
  }

  // 严格模式下模板里不能直接调 concat，地址在这里拼好。
  get href() {
    return "/video-room/immersive?topic=" + this.topic?.id;
  }

  <template>
    {{#if this.visible}}
      <a class="video-room-entry" href={{this.href}}>
        {{dIcon "mobile-screen"}}
        <span>{{i18n "video_room.open_immersive"}}</span>
      </a>
    {{/if}}
  </template>
}
