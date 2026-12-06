import { registerReviewableTypeLabel } from "discourse/components/reviewable/item";
import { withPluginApi } from "discourse/lib/plugin-api";

/**
 * 让 /review 认识我们自己的审核类型：
 *   1. 注册渲染用的组件，否则核心找不到会报 fullName 非法、整页打不开；
 *   2. 换掉标题（默认会写成「帖子被标记为」）；
 *   3. 换掉它自己那一套分数文案，别把「此」显示成 this。
 */
export default {
  name: "video-room-reviewable",

  initialize() {
    registerReviewableTypeLabel(
      "ReviewableVideoRoomDanmaku",
      "video_room.review_label"
    );

    withPluginApi((api) => {
      api.registerReviewableComponent(
        "ReviewableVideoRoomDanmaku",
        async () =>
          (await import("../components/reviewable-video-room-danmaku.gjs"))
            .default
      );
    });
  },
};
