import { withPluginApi } from "discourse/lib/plugin-api";
import VideoRoomImmersiveButton from "../components/video-room-immersive-button.gjs";
import VideoRoomPostMore from "../components/video-room-post-more.gjs";
import VideoRoomTopicPlayer from "../components/video-room-topic-player.gjs";

export default {
  name: "video-room-immersive-entry",

  initialize() {
    withPluginApi((api) => {
      // 视频内页顶部的播放器（照旧版视频页：播放器 + 分集胶囊 + 弹幕）
      api.renderInOutlet("topic-above-post-stream", VideoRoomTopicPlayer);

      // 首楼正文的展开 / 收起：走官方 wrapper outlet 的 __after 子口
      api.renderAfterWrapperOutlet(
        "post-content-cooked-html",
        VideoRoomPostMore
      );

      // 动作排里的「沉浸」入口：官方 DAG，PC 与手机都出现
      api.registerValueTransformer(
        "post-menu-buttons",
        ({ value: dag, context }) => {
          if (context.post?.post_number !== 1) {
            return;
          }
          dag.add("video-room-immersive", VideoRoomImmersiveButton, {
            before: "reply",
          });
        }
      );
    });
  },
};
