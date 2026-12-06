import Component from "@glimmer/component";
import { on } from "@ember/modifier";
import { trustHTML } from "@ember/template";
import DUserLink from "discourse/ui-kit/d-user-link";
import dAvatar, { classesForUser } from "discourse/ui-kit/helpers/d-avatar";
import dFormatDate from "discourse/ui-kit/helpers/d-format-date";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

/**
 * 视频分类列表里的一格（桌面与手机共用），版式照 kpann video page：
 * 缩略图在上（16:9、直角），下面一行「头像 + 文字列」，
 * 文字列第一块是标题（两行封顶），第二块是元信息单行。
 * 外观零装饰：没有边框、圆角、阴影、hover 抬升——只要布局。
 *
 * 只管「长什么样」，不管「在哪个分类出现」：分类判断在
 * connectors/topic-list-item 那一个地方做。
 */
export default class VideoRoomListCard extends Component {
  get topic() {
    return this.args.topic || this.args.outletArgs?.topic;
  }

  // 封面：优先插件字段（生产由 kpann-video-page 写入），退回核心的 image_url。
  get cover() {
    // 封面：本插件自己解析出来的优先（video_room_meta.cover_url），
    // 老字段与核心 image_url 只作回退。
    const raw =
      this.topic?.video_room_meta?.cover_url ||
      this.topic?.kpann_cover_url ||
      this.topic?.image_url;
    if (!raw) {
      return null;
    }
    try {
      // 站内相对路径要补当前域名；外站地址（YouTube 封面这类）原样返回。
      // 之前无条件拼 window.location.origin + pathname，会把
      // i.ytimg.com 换成我们的域名，图 404。
      const parsed = new URL(raw, window.location.origin);
      return parsed.href;
    } catch {
      return null;
    }
  }

  get creator() {
    return this.topic?.creator || null;
  }

  get username() {
    return this.topic?.creator?.username || null;
  }

  // 头像框/名牌这些装扮类由原生 classesForUser 提供，跟核心列表行一致
  get creatorClasses() {
    return this.creator ? classesForUser(this.creator).join(" ") : "";
  }

  /** 时长角标：只有真的拿到秒数才画，不猜。 */
  get duration() {
    const seconds = Number(
      this.topic?.video_room_meta?.duration_seconds ??
        this.topic?.kpann_duration,
    );
    if (!seconds || seconds <= 0) {
      return null;
    }
    const pad = (n) => String(n).padStart(2, "0");
    const h = Math.floor(seconds / 3600);
    const m = Math.floor((seconds % 3600) / 60);
    const s = Math.floor(seconds % 60);
    return h > 0 ? h + ":" + pad(m) + ":" + pad(s) : m + ":" + pad(s);
  }

  get likes() {
    return this.topic?.like_count || 0;
  }

  get replies() {
    return Math.max((this.topic?.posts_count || 1) - 1, 0);
  }

  get views() {
    return this.topic?.views || 0;
  }

  get title() {
    // 核心的 topic.fancyTitle 是已经转义好的安全 HTML（&lsquo; &mdash; 这些），
    // 核心自己用 {{~trustHTML @topic.fancyTitle~}} 渲染。
    // 这里直接插值会把实体原样显示成文字。
    return trustHTML(
      this.topic?.fancy_title || this.topic?.title || ""
    );
  }

  // 未读：核心在行上打 unread。只用来加一个 6px 呼吸点与标题字重，
  // 不改结构，也不自己染色（颜色走 --tertiary）。
  get unread() {
    return !!this.args.outletArgs?.unread || !!this.topic?.unread;
  }

  get bumpedTitle() {
    return this.topic?.bumpedAtTitle || null;
  }

  get lastUrl() {
    return this.topic?.lastPostUrl || this.topic?.url;
  }

  <template>
    <td class="topic-list-data vr-video-card__cell" colspan="99">
      <a
        class="vr-video-card"
        data-topic-id={{this.topic.id}}
        href={{this.topic.url}}
        {{on "click" @navigateToTopic}}
      >
        <span class="vr-video-card__thumb {{unless this.cover 'is-empty'}}">
          {{#if this.cover}}
            <img alt="" loading="lazy" src={{this.cover}} />
          {{else}}
            {{! 没封面：双层虚线轨道做播放徽章，别只放一只孤零零的图标。 }}
            <span class="vr-video-card__placeholder">
              {{dIcon "play"}}
            </span>
          {{/if}}

          {{! hover 才淡入的玻璃态播放徽章：平时不抢封面，指上去才说「这是视频」。 }}
          {{#if this.cover}}
            <span aria-hidden="true" class="vr-video-card__play">
              {{dIcon "play"}}
            </span>
          {{/if}}

          {{#if this.duration}}
            <span class="vr-video-card__duration">{{this.duration}}</span>
          {{/if}}
        </span>

        <span class="vr-video-card__info">
          {{#if this.creator}}
            <DUserLink
              class="vr-video-card__avatar {{this.creatorClasses}}"
              @ariaLabel={{this.username}}
              @href={{this.creator.path}}
              @username={{this.creator.username}}
            >
              {{dAvatar this.creator imageSize="medium"}}
            </DUserLink>
          {{/if}}

          <span class="vr-video-card__text">
            <span class="vr-video-card__title">
              {{#if this.unread}}
                <span aria-hidden="true" class="vr-video-card__dot"></span>
              {{/if}}
              {{this.title}}
            </span>

            <span class="vr-video-card__meta">
              {{#if this.username}}
                <span class="vr-video-card__user">{{this.username}}</span>
              {{/if}}
              {{! 0 不画：四个「0 0 0」并排只是噪音，反而把真正的数字淡掉了。 }}
              {{#if this.likes}}
                <span
                  class="vr-video-card__stat"
                  title={{i18n "video_room.like"}}
                >
                  {{dIcon "heart"}}<span>{{this.likes}}</span>
                </span>
              {{/if}}
              {{#if this.replies}}
                <span
                  class="vr-video-card__stat"
                  title={{i18n "video_room.comment"}}
                >
                  {{dIcon "comment"}}<span>{{this.replies}}</span>
                </span>
              {{/if}}
              {{#if this.views}}
                <span
                  class="vr-video-card__stat"
                  title={{i18n "video_room.views"}}
                >
                  {{dIcon "eye"}}<span>{{this.views}}</span>
                </span>
              {{/if}}
              <span class="vr-video-card__time" title={{this.bumpedTitle}}>
                {{dFormatDate this.topic.bumpedAt format="tiny" noTitle="true"}}
              </span>
            </span>
          </span>
        </span>
      </a>
    </td>
  </template>
}
