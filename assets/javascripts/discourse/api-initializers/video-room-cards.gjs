import { apiInitializer } from "discourse/lib/api";

/**
 * 视频分类列表：只给「正在看的那个分类」加一个类，不改核心结构。
 *
 * 后台「视频房间读取的分类」(video_room_category) 指向哪个分类，
 * 就只有打开那个分类的列表时 topic-list 会多一个 topic-list--video-room，
 * 栅格样式全挂在这个类下面。
 *
 * 为什么不用 body.category-video：那是硬编码 slug，换分类就失效；
 * 而且只要帖子属于该分类，首页 /latest、标签页也会跟着变样，
 * 正是「在别的地方也生效」。
 *
 * 这里读的是核心自己用的那个 category（topicTrackingState.filterCategory，
 * 决定「当前这个列表是不是某个分类的列表」），不是帖子自己的分类：
 *  · 分类页 /c/video/5        → 有类
 *  · 全域列表 /latest、/top   → 无类
 *  · 标签页 /tag/xxx          → 无类
 *  · 别的分类 /c/general/4    → 无类
 * 后台设置留空 = 一处都不生效。
 */
export default apiInitializer((api) => {
  const siteSettings = api.container.lookup("service:site-settings");
  const topicTrackingState = api.container.lookup(
    "service:topic-tracking-state"
  );

  const inVideoCategory = () => {
    if (!siteSettings.video_room_enabled) {
      return false;
    }
    const target = Number(siteSettings.video_room_category);
    if (!target) {
      return false;
    }
    const category = topicTrackingState.filterCategory;
    if (!category) {
      return false;
    }
    if (Number(category.id) === target) {
      return true;
    }
    // 子分类：父分类是它也算（只看当前列表的分类，不看帖子的）
    return Number(category.parent_category_id) === target;
  };

  api.registerValueTransformer("topic-list-class", ({ value }) => {
    if (inVideoCategory()) {
      value.push("topic-list--video-room");
    }
    return value;
  });
});
