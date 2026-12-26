import { click, render, waitUntil } from "@ember/test-helpers";
import { module, test } from "qunit";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import { logIn } from "discourse/tests/helpers/qunit-helpers";
import DanmakuList from "discourse/plugins/discourse-video-room/discourse/components/video-room-danmaku-list";
import { DanmakuSnapshot } from "discourse/plugins/discourse-video-room/discourse/lib/danmaku-data";

module("Integration | Component | video-room danmaku list", function (hooks) {
  setupRenderingTest(hooks);

  test("bounds DOM rows, freezes arrivals, merges with the same scroll anchor, and unsubscribes", async function (assert) {
    const records = Array.from({ length: 3000 }, (_, i) => ({
      id: i + 1,
      at_ms: i * 100,
      body: `row ${i}`,
      username: "user",
    }));
    const session = {
      listeners: new Set(),
      createSnapshot: async () => {
        const copy = records.slice();
        const counts = new Map();
        copy.forEach((r) =>
          counts.set(
            Math.floor(r.at_ms / 60000),
            (counts.get(Math.floor(r.at_ms / 60000)) || 0) + 1
          )
        );
        return new DanmakuSnapshot(
          {
            snapshot_id: Math.max(...copy.map((r) => r.id)),
            buckets: [...counts].map(([minute, count]) => ({ minute, count })),
          },
          async (minute) =>
            copy.filter((r) => Math.floor(r.at_ms / 60000) === minute)
        );
      },
    };
    this.session = session;
    this.getCurrentMs = () => 120000;
    await render(
      <template>
        <DanmakuList
          @getCurrentMs={{this.getCurrentMs}}
          @open={{true}}
          @session={{this.session}}
        />
      </template>
    );
    await waitUntil(
      () => this.element.querySelector(".dm-list__body")?.scrollTop > 0
    );
    assert.true(
      this.element.querySelectorAll(".dm-list__row").length < 60,
      "only a virtual window is mounted"
    );
    const viewport = this.element.querySelector(".dm-list__body");
    const before = viewport.scrollTop;
    const newRow = { id: 4001, at_ms: 1, body: "new row" };
    records.splice(1, 0, newRow);
    session.listeners.forEach((f) => f(newRow));
    await waitUntil(() =>
      this.element.querySelector(".dm-list__toolbar").textContent.includes("1")
    );
    assert.strictEqual(
      viewport.scrollTop,
      before,
      "arrival did not shift the list"
    );
    await click(".dm-list__toolbar button");
    await waitUntil(() => viewport.scrollTop === before + 40);
    assert.strictEqual(
      viewport.scrollTop,
      before + 40,
      "same anchored row after insertion above it"
    );
    await render(<template></template>);
    assert.strictEqual(
      session.listeners.size,
      0,
      "close removes its realtime listener"
    );
  });

  test("a fully loaded session opens without any request and puts the menu under the row", async function (assert) {
    logIn(this.owner);
    const rows = [1, 2, 3, 4].map((id) => ({
      id,
      at_ms: id * 1000,
      body: `row ${id}`,
      username: "u",
    }));
    let remote = 0;
    this.session = {
      listeners: new Set(),
      complete: true,
      snapshotId: 4,
      loadPromise: Promise.resolve(),
      rows,
      createSnapshot: async () => {
        remote++;
        throw new Error("should not be called");
      },
    };
    this.getCurrentMs = () => 0;
    await render(
      <template>
        <DanmakuList
          @getCurrentMs={{this.getCurrentMs}}
          @open={{true}}
          @session={{this.session}}
        />
      </template>
    );
    await waitUntil(
      () => this.element.querySelectorAll(".dm-list__content").length === 4
    );
    assert.strictEqual(remote, 0, "rows came from the session, no request");
    assert.dom(".dm-list__placeholder").doesNotExist();
    assert
      .dom(".dm-list__toolbar span")
      .doesNotExist("no loading state for in-memory rows");

    const second = this.element.querySelectorAll(".dm-list__content")[1];
    await click(second);
    assert
      .dom(".dm-list__popover")
      .exists({ count: 1 }, "one popover for the whole list");
    assert
      .dom(".dm-list__row .dm-list__menu")
      .doesNotExist("menu is not inside any row");
    const rowBox = second.closest(".dm-list__slot").getBoundingClientRect();
    const popBox = this.element
      .querySelector(".dm-list__popover")
      .getBoundingClientRect();
    assert.true(
      popBox.top >= rowBox.bottom - 1,
      "popover starts below the clicked row and does not cover it"
    );
  });
});
