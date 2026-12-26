import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import DiscourseRoute from "discourse/routes/discourse";
import { i18n } from "discourse-i18n";
import categoryListUrl from "../lib/category-url.js";
import mapTopics from "../lib/topic-list.js";

/**
 * 沉浸式：竖着一屏一支视频，手机主用。
 *
 * 与 /video-room 共用同一份数据来源（分类里的主题列表 + 首楼 cooked），
 * 区别只在呈现：一屏一支、scroll-snap 吸附、右侧竖排动作栏。
 *
 * 分类一页只给 30 条；滑到最后几屏时组件按 moreUrl 取下一页，
 * 接着往后拼（不再只认第一页）。
 */
export default class VideoRoomImmersiveRoute extends DiscourseRoute {
  @service siteSettings;

  queryParams = { topic: { refreshModel: true }, v: { refreshModel: false } };

  #previousHeader;

  #previousSidebar;

  titleToken() {
    return i18n("video_room.list_title");
  }

  async model(params) {
    const initialTopic = Number(params.topic) > 0 ? Number(params.topic) : null;
    const initialVideoIndex = Number(params.v) > 0 ? Number(params.v) : 0;
    const category = this.siteSettings.video_room_category;

    if (!category) {
      return {
        slides: [],
        initialTopic,
        initialVideoIndex,
        moreUrl: null,
        categoryId: null,
      };
    }

    const data = await ajax(categoryListUrl(category), { data: { page: 0 } });

    return {
      slides: mapTopics(data, {
        withExcerpt: true,
        allowedHosts: this.siteSettings.video_room_allowed_video_hosts,
      }),
      initialTopic,
      initialVideoIndex,
      moreUrl: data.topic_list?.more_topics_url || null,
      categoryId: Number(category),
    };
  }

  activate() {
    super.activate(...arguments);

    const application = this.controllerFor("application");
    this.#previousHeader = application.showSiteHeader;
    this.#previousSidebar = application.sidebarDisabledRouteOverride;

    application.setProperties({
      showSiteHeader: false,
      sidebarDisabledRouteOverride: true,
    });
  }

  deactivate() {
    super.deactivate(...arguments);

    this.controllerFor("application").setProperties({
      showSiteHeader: this.#previousHeader,
      sidebarDisabledRouteOverride: this.#previousSidebar,
    });
  }
}
