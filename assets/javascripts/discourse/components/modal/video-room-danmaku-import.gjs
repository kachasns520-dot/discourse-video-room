import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import DModal from "discourse/ui-kit/d-modal";
import { i18n } from "discourse-i18n";

/**
 * 把 B 站一集的弹幕导进这一帖的某一集。
 *
 * 三个输入：BV 号、导入到第几集、时间偏移（秒）。
 * 合集里一集一个 BV，一集导一次；B 站是同一个多 P 稿件时改「第几个 P」。
 */
export default class VideoRoomDanmakuImportModal extends Component {
  @tracked bv = "";
  @tracked offsetSeconds = "0";
  @tracked page = "1";
  @tracked busy = false;
  @tracked resultText = null;
  @tracked errorText = null;
  @tracked videoIndex;

  constructor() {
    super(...arguments);
    this.videoIndex = this.args.model?.videoIndex ?? 0;
  }

  get episodes() {
    return this.args.model?.episodes || [];
  }

  get canSubmit() {
    return !this.busy && this.bv.trim().length > 0;
  }

  @action
  updateBv(event) {
    this.bv = event.target.value;
  }

  @action
  updateOffset(event) {
    this.offsetSeconds = event.target.value;
  }

  @action
  updatePage(event) {
    this.page = event.target.value;
  }

  @action
  updateIndex(event) {
    this.videoIndex = Number(event.target.value);
  }

  @action
  async submit() {
    if (!this.canSubmit) {
      return;
    }

    this.busy = true;
    this.resultText = null;
    this.errorText = null;

    try {
      const data = await ajax(`/video-room/danmaku_import/${this.args.model.topicId}`, {
        type: "POST",
        data: {
          bv: this.bv.trim(),
          video_index: this.videoIndex,
          offset_ms: Math.round(Number(this.offsetSeconds || 0) * 1000),
          page: Number(this.page || 1),
        },
      });

      this.resultText = i18n("video_room.import.done", {
        imported: data.imported,
        skipped: data.skipped,
        total: data.total,
      });
    } catch (error) {
      popupAjaxError(error);
      this.errorText = i18n("video_room.import.failed");
    } finally {
      this.busy = false;
    }
  }

  <template>
    <DModal
      @closeModal={{@closeModal}}
      @title={{i18n "video_room.import.title"}}
      class="vr-import-modal"
    >
      <:body>
        <p class="vr-import-modal__hint">{{i18n "video_room.import.hint"}}</p>

        <label class="vr-import-modal__row">
          <span>{{i18n "video_room.import.bv"}}</span>
          <input
            placeholder="BV1..."
            type="text"
            value={{this.bv}}
            {{on "input" this.updateBv}}
          />
        </label>

        <label class="vr-import-modal__row">
          <span>{{i18n "video_room.import.episode"}}</span>
          <select {{on "change" this.updateIndex}}>
            {{#each this.episodes as |episode|}}
              <option selected={{eq episode.index this.videoIndex}} value={{episode.index}}>
                {{episode.name}}
              </option>
            {{/each}}
          </select>
        </label>

        <label class="vr-import-modal__row">
          <span>{{i18n "video_room.import.offset"}}</span>
          <input
            step="0.1"
            type="number"
            value={{this.offsetSeconds}}
            {{on "input" this.updateOffset}}
          />
        </label>

        <label class="vr-import-modal__row">
          <span>{{i18n "video_room.import.page"}}</span>
          <input
            min="1"
            type="number"
            value={{this.page}}
            {{on "input" this.updatePage}}
          />
        </label>

        {{#if this.resultText}}
          <p class="vr-import-modal__ok">{{this.resultText}}</p>
        {{/if}}
        {{#if this.errorText}}
          <p class="vr-import-modal__error">{{this.errorText}}</p>
        {{/if}}
      </:body>

      <:footer>
        <button
          class="btn btn-primary"
          disabled={{not this.canSubmit}}
          type="button"
          {{on "click" this.submit}}
        >
          {{i18n "video_room.import.submit"}}
        </button>
      </:footer>
    </DModal>
  </template>
}
