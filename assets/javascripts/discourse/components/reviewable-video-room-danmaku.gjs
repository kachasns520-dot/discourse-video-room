import Component from "@glimmer/component";
import { i18n } from "discourse-i18n";

/**
 * 弹幕在 /review 里的那一块内容：显示这条弹幕的正文、它属于哪个话题、
 * 以及是谁发的。动作按钮由核心的 reviewable/item 统一渲染。
 */
export default class ReviewableVideoRoomDanmakuBody extends Component {
  get body() {
    return (
      this.args.reviewable?.payload?.danmaku_body ||
      this.args.reviewable?.danmaku_body ||
      ""
    );
  }

  get topicTitle() {
    return this.args.reviewable?.topic_title || "";
  }

  get author() {
    return this.args.reviewable?.target_created_by?.username || "";
  }

  <template>
    <div class="review-item__meta-content">
      <div class="review-item__meta-label">{{i18n
          "video_room.review_topic"
        }}</div>
      <div class="review-item__meta-topic-title">{{this.topicTitle}}</div>

      <div class="review-item__meta-label">{{i18n
          "video_room.review_author"
        }}</div>
      <div class="review-item__meta-flagged-user">{{this.author}}</div>
    </div>

    <div class="review-item__post">
      <div class="review-item__post-content-wrapper">
        <div class="review-item__post-content">{{this.body}}</div>
      </div>
    </div>
  </template>
}
