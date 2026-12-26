import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import PreloadStore from "discourse/lib/preload-store";
import DiscourseRoute from "discourse/routes/discourse";
import { i18n } from "discourse-i18n";
import categoryListUrl from "../lib/category-url.js";
import mapTopics from "../lib/topic-list.js";
import videoSources from "../lib/video-sources.js";

/**
 * 视频房间（桌面）。
 *
 * 数据在路由的 model() 里取好再交给组件，组件只负责画：
 * 分类列表来自 /c/:id.json，当前这一帖来自 /t/:id.json，
 * 视频清单由 video-sources 从首楼 cooked 里认核心已经渲染好的节点。
 *
 * 分类一页只给 30 条，所以把 more_topics_url 一起带回组件，
 * 滚到列表底部时按这个地址取下一页（不再只认第一页）。
 */

export default class VideoRoomRoute extends DiscourseRoute {
  @service siteSettings;

  queryParams = { topic: { refreshModel: true }, v: { refreshModel: true } };

  #previousHeader;

  #previousSidebar;

  titleToken() {
    return i18n("video_room.list_title");
  }

  async model(params) {
    const initialVideo = Number.isFinite(Number(params.v))
      ? Number(params.v)
      : 0;
    const category = this.siteSettings.video_room_category;

    if (!category) {
      return {
        topics: [],
        topicId: null,
        videos: [],
        initialVideo: 0,
        moreUrl: null,
        categoryId: null,
      };
    }

    const list = await ajax(categoryListUrl(category), { data: { page: 0 } });
    const topics = mapTopics(list);
    const moreUrl = list.topic_list?.more_topics_url || null;

    const topicId =
      Number(params.topic) > 0 ? Number(params.topic) : topics[0]?.id || null;
    if (!topicId) {
      return {
        topics,
        topicId: null,
        videos: [],
        initialVideo: 0,
        moreUrl,
        categoryId: Number(category),
      };
    }

    const detail = await ajax("/t/" + topicId + ".json");
    // 同一份数据给评论面板用：core 的 loadTopicView 先查 PreloadStore，
    // 命中就不发请求。不拨过来的话，切到「评论」tab 会再拉一遍同样的东西。
    PreloadStore.store(`topic_${topicId}`, detail);
    const firstPost = detail.post_stream?.posts?.[0] || null;
    const videos = videoSources(
      firstPost?.cooked || "",
      this.siteSettings.video_room_allowed_video_hosts
    );

    return {
      topics,
      topicId,
      detail,
      firstPost,
      videos,
      moreUrl,
      categoryId: Number(category),
      initialVideo: Math.min(
        Math.max(0, initialVideo),
        Math.max(0, videos.length - 1)
      ),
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
