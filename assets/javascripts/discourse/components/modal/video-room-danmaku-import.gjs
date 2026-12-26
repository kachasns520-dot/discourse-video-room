import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import DModal from "discourse/ui-kit/d-modal";
import dFormatDate from "discourse/ui-kit/helpers/d-format-date";
import { i18n } from "discourse-i18n";

export default class VideoRoomDanmakuImportModal extends Component {
  @tracked bv = "";
  @tracked offsetSeconds = "0";
  @tracked page = "1";
  @tracked busy = false;
  @tracked polling = false;
  @tracked resultText = null;
  @tracked errorText = null;
  @tracked videoIndex;
  @tracked subscription = null;
  @tracked syncBusy = false;
  @tracked syncError = null;
  token = null;
  pollTimer = null;
  pollCount = 0;

  constructor() {
    super(...arguments);
    this.videoIndex = this.args.model?.videoIndex ?? 0;
    this.loadSubscription();
  }

  willDestroy() {
    super.willDestroy(...arguments);
    this.polling = false;
    if (this.pollTimer) {
      clearTimeout(this.pollTimer);
      this.pollTimer = null;
    }
  }

  get episodes() {
    return this.args.model?.episodes || [];
  }

  get canSubmit() {
    return !this.busy && this.bv.trim().length > 0;
  }

  get syncEnabled() {
    return !!this.subscription?.enabled;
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
    this.loadSubscription();
  }

  @action
  async loadSubscription() {
    const index = this.videoIndex;
    try {
      const data = await ajax(
        `/video-room/danmaku_sync/${this.args.model.topicId}/${index}`
      );
      if (index !== this.videoIndex) {
        return;
      }
      this.subscription = data.subscription || null;
      if (this.subscription) {
        this.bv = this.subscription.bvid || this.bv;
        this.page = String(this.subscription.page ?? this.page);
        this.offsetSeconds = String((this.subscription.offset_ms || 0) / 1000);
      }
      this.syncError = null;
    } catch {
      if (index === this.videoIndex) {
        this.subscription = null;
      }
    }
  }

  @action
  async toggleSync() {
    if (this.syncBusy) {
      return;
    }
    this.syncBusy = true;
    this.syncError = null;
    try {
      const endpoint = this.syncEnabled ? "disable" : "enable";
      await ajax(
        `/video-room/danmaku_sync/${this.args.model.topicId}/${this.videoIndex}/${endpoint}`,
        {
          type: "POST",
          data: {
            bvid: this.bv.trim(),
            page: Number(this.page || 1),
            offset_ms: Math.round(Number(this.offsetSeconds || 0) * 1000),
          },
        }
      );
      await this.loadSubscription();
    } catch (error) {
      this.syncError = i18n("video_room.sync.toggle_failed");
      popupAjaxError(error);
    } finally {
      this.syncBusy = false;
    }
  }

  @action
  async syncNow() {
    if (this.syncBusy) {
      return;
    }
    this.syncBusy = true;
    this.syncError = null;
    try {
      await ajax(
        `/video-room/danmaku_sync/${this.args.model.topicId}/${this.videoIndex}/run`,
        { type: "POST" }
      );
      this.resultText = i18n("video_room.sync.queued");
    } catch (error) {
      this.syncError = i18n("video_room.sync.run_failed");
      popupAjaxError(error);
    } finally {
      this.syncBusy = false;
    }
  }

  @action
  async submit() {
    if (!this.canSubmit) {
      return;
    }
    this.busy = true;
    this.resultText = null;
    this.errorText = null;
    this.token = null;
    this.pollCount = 0;

    try {
      const data = await ajax(
        `/video-room/danmaku_import/${this.args.model.topicId}`,
        {
          type: "POST",
          data: {
            bv: this.bv.trim(),
            video_index: this.videoIndex,
            offset_ms: Math.round(Number(this.offsetSeconds || 0) * 1000),
            page: Number(this.page || 1),
          },
        }
      );
      this.token = data.token;
      if (!this.token) {
        this.errorText = i18n("video_room.import.failed");
        this.busy = false;
        return;
      }
      this.resultText = i18n("video_room.import.queued");
      this.polling = true;
      this.pollStatus();
    } catch (error) {
      popupAjaxError(error);
      this.errorText = i18n("video_room.import.failed");
      this.busy = false;
    }
  }

  async pollStatus() {
    if (!this.token || !this.polling) {
      return;
    }
    try {
      const data = await ajax(
        `/video-room/danmaku_import/${this.args.model.topicId}/status/${this.token}`
      );
      if (data.status === "done") {
        this.resultText = i18n("video_room.import.done", {
          imported: data.imported || 0,
          skipped: data.skipped || 0,
          total: data.total || 0,
        });
        this.busy = false;
        this.polling = false;
        await this.loadSubscription();
        return;
      }
      if (data.status === "failed") {
        this.errorText = i18n("video_room.import.failed");
        this.busy = false;
        this.polling = false;
        return;
      }
      this.resultText = i18n("video_room.import.processing", {
        imported: data.imported || 0,
      });
      this.pollCount += 1;
      if (this.pollCount > 200) {
        this.errorText = i18n("video_room.import.failed");
        this.busy = false;
        this.polling = false;
        return;
      }
      this.pollTimer = setTimeout(() => this.pollStatus(), 1500);
    } catch (error) {
      popupAjaxError(error);
      this.errorText = i18n("video_room.import.failed");
      this.busy = false;
      this.polling = false;
    }
  }

  <template>
    <DModal
      class="vr-import-modal"
      @closeModal={{@closeModal}}
      @title={{i18n "video_room.import.title"}}
    >
      <:body>
        <div class="vr-import-modal__content">
          <p class="vr-import-modal__hint">{{i18n "video_room.import.hint"}}</p>

          <div class="vr-import-modal__form">
            <label class="vr-import-modal__field vr-import-modal__field--full">
              <span>{{i18n "video_room.import.bv"}}</span>
              <input
                placeholder={{i18n "video_room.bv_placeholder"}}
                type="text"
                value={{this.bv}}
                {{on "input" this.updateBv}}
              />
            </label>

            <label class="vr-import-modal__field vr-import-modal__field--full">
              <span>{{i18n "video_room.import.episode"}}</span>
              <select {{on "change" this.updateIndex}}>
                {{#each this.episodes as |episode|}}
                  <option
                    selected={{eq episode.index this.videoIndex}}
                    value={{episode.index}}
                  >
                    {{episode.name}}
                  </option>
                {{/each}}
              </select>
            </label>

            <div class="vr-import-modal__field-row">
              <label class="vr-import-modal__field">
                <span>{{i18n "video_room.import.offset"}}</span>
                <input
                  step="0.1"
                  type="number"
                  value={{this.offsetSeconds}}
                  {{on "input" this.updateOffset}}
                />
              </label>
              <label class="vr-import-modal__field">
                <span>{{i18n "video_room.import.page"}}</span>
                <input
                  min="1"
                  type="number"
                  value={{this.page}}
                  {{on "input" this.updatePage}}
                />
              </label>
            </div>
          </div>

          {{#if this.resultText}}<p
              class="vr-import-modal__feedback is-success"
            >{{this.resultText}}</p>{{/if}}
          {{#if this.errorText}}<p
              class="vr-import-modal__feedback is-error"
            >{{this.errorText}}</p>{{/if}}

          <section
            aria-label={{i18n "video_room.sync.title"}}
            class="vr-import-modal__sync"
          >
            <div class="vr-import-modal__sync-head">
              <div class="vr-import-modal__sync-copy">
                <h3>{{i18n "video_room.sync.title"}}</h3>
                <p>{{i18n "video_room.sync.hint"}}</p>
              </div>
              <button
                aria-pressed={{if this.syncEnabled "true" "false"}}
                class="vr-import-modal__switch {{if this.syncEnabled 'is-on'}}"
                disabled={{this.syncBusy}}
                type="button"
                {{on "click" this.toggleSync}}
              >
                <span
                  aria-hidden="true"
                  class="vr-import-modal__switch-track"
                ><span class="vr-import-modal__switch-thumb"></span></span>
                <span>{{if
                    this.syncEnabled
                    (i18n "video_room.sync.enabled")
                    (i18n "video_room.sync.off_label")
                  }}</span>
              </button>
            </div>

            <div class="vr-import-modal__sync-actions">
              <button
                class="btn btn-default"
                disabled={{this.syncBusy}}
                type="button"
                {{on "click" this.syncNow}}
              >{{i18n "video_room.sync.run_now"}}</button>
            </div>

            {{#if this.subscription}}
              <dl class="vr-import-modal__sync-stats">
                <div><dt>{{i18n "video_room.sync.next_sync_at"}}</dt><dd>{{if
                      this.subscription.next_sync_at
                      (dFormatDate
                        this.subscription.next_sync_at format="medium"
                      )
                      "-"
                    }}</dd></div>
                <div><dt>{{i18n "video_room.sync.last_new_count"}}</dt><dd
                  >{{this.subscription.last_new_count}}</dd></div>
                <div><dt>{{i18n "video_room.sync.empty_runs"}}</dt><dd
                  >{{this.subscription.consecutive_empty_runs}}</dd></div>
              </dl>
              {{#if this.subscription.last_error}}<p
                  class="vr-import-modal__sync-error"
                >{{this.subscription.last_error}}</p>{{/if}}
            {{/if}}
            {{#if this.syncError}}<p
                class="vr-import-modal__feedback is-error"
              >{{this.syncError}}</p>{{/if}}
          </section>
        </div>
      </:body>

      <:footer>
        <button
          class="btn btn-primary"
          disabled={{not this.canSubmit}}
          type="button"
          {{on "click" this.submit}}
        >
          {{if
            this.busy
            (i18n "video_room.import.processing")
            (i18n "video_room.import.submit")
          }}
        </button>
      </:footer>
    </DModal>
  </template>
}
