import { concat } from "@ember/helper";
import { on } from "@ember/modifier";
import dAvatar from "discourse/ui-kit/helpers/d-avatar";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

/**
 * 沉浸页右侧竖排互动栏。
 *
 * 纯展示：只把值画出来、把点击转给调用方，自己不持状态。
 * 从主组件拆出来的原因：这一列在每次滑屏、每条弹幕到达时都会跟着重算，
 * 而那些重算只影响 5 个数字；拆开之后父模板的重渲染不会再穿透整列。
 *
 * 按钮顺序照 LightSNS 的实测版式：头像+关注 / 喜欢 / 评论 / 收藏 / 分享 / 弹幕。
 */
export default <template>
  <div class="vr-immersive__actions {{if @ready '' 'is-loading'}}">
    {{#if @author}}
      <div class="vr-immersive__avatar-wrap">
        <a class="vr-immersive__avatar" href={{concat "/u/" @author}}>
          {{dAvatar @creator imageSize="large"}}
        </a>
        <button
          class="vr-immersive__follow {{if @following 'is-on'}}"
          title={{i18n "video_room.follow"}}
          type="button"
          {{on "click" @onFollow}}
        >
          {{dIcon (if @following "check" "plus")}}
        </button>
      </div>
    {{/if}}

    <button
      class="vr-immersive__action {{if @liked 'is-on'}}"
      disabled={{not @canLike}}
      title={{i18n "video_room.like"}}
      type="button"
      {{on "click" @onLike}}
    >
      {{dIcon "heart"}}
      <span>{{if @likeCount @likeCount (i18n "video_room.like")}}</span>
    </button>

    <button
      class="vr-immersive__action"
      title={{i18n "video_room.comment"}}
      type="button"
      {{on "click" @onComments}}
    >
      {{dIcon "comment"}}
      <span>{{if
          @commentCount
          @commentCount
          (i18n "video_room.comment")
        }}</span>
    </button>

    <button
      class="vr-immersive__action {{if @bookmarked 'is-on'}}"
      title={{i18n "video_room.collect"}}
      type="button"
      {{on "click" @onBookmark}}
    >
      {{dIcon "star"}}
      <span>{{i18n "video_room.collect"}}</span>
    </button>

    <button
      class="vr-immersive__action"
      title={{i18n "video_room.share"}}
      type="button"
      {{on "click" @onShare}}
    >
      {{dIcon "share"}}
      <span>{{i18n "video_room.share"}}</span>
    </button>

    {{! 有弹幕时这颗键显示条数，没有才显示「弹幕」两个字；B 站不显示 }}
    {{#if @danmakuAvailable}}
      <button
        class="vr-immersive__action {{if @sheetOpen 'is-on'}}"
        title={{i18n "video_room.danmaku"}}
        type="button"
        {{on "click" @onDanmaku}}
      >
        {{dIcon "comment-dots"}}
        <span>{{if
            @danmakuCount
            @danmakuCount
            (i18n "video_room.danmaku")
          }}</span>
      </button>
    {{/if}}
  </div>
</template>
