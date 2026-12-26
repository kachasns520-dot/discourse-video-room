import Component from "@glimmer/component";
import { service } from "@ember/service";
import VideoRoomListCard from "../../components/video-room-list-card.gjs";

/**
 * 视频分类的列表行：接管整行内容（官方 `topic-list-item` wrapper outlet）。
 *
 * 只替换 <tr> 里的那串 <td>，<tr> 仍是核心的：整行点击、键盘导航、
 * 批量选择、置顶展开都照旧。
 *
 * 判据同样是「当前这个列表是不是后台设置的那个分类」，
 * 与 api-initializers/video-room-cards 用同一个来源（当前列表的分类），
 * 不是帖子自己的分类——否则 /latest 里那几条视频帖也会被换成卡片。
 *
 * 不在那个分类里就走 {{yield}}，把核心原来的行原样交回去。
 */
export default class VideoRoomCardConnector extends Component {
  @service siteSettings;
  @service topicTrackingState;

  get inVideoCategory() {
    if (!this.siteSettings.video_room_enabled) {
      return false;
    }
    const target = Number(this.siteSettings.video_room_category);
    if (!target) {
      return false;
    }
    const category = this.topicTrackingState.filterCategory;
    if (!category) {
      return false;
    }
    if (Number(category.id) === target) {
      return true;
    }
    // 子分类：父分类是它也算（只看当前列表的分类，不看帖子的）
    return Number(category.parent_category_id) === target;
  }

  <template>
    {{#if this.inVideoCategory}}
      <VideoRoomListCard
        @navigateToTopic={{@outletArgs.navigateToTopic}}
        @topic={{@outletArgs.topic}}
      />
    {{else}}
      {{yield}}
    {{/if}}
  </template>
}
