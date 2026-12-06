import { module, test } from "qunit";
import {
  aspectFromSize,
  ratioOf,
  resolveYoutubeAspect,
} from "discourse/plugins/discourse-video-room/discourse/lib/youtube-aspect";

function memoryStore() {
  const data = new Map();
  return {
    getItem: (key) => data.get(key) ?? null,
    setItem: (key, value) => data.set(key, value),
  };
}

module("Unit | Lib | youtube-aspect", function () {
  test("pixel sizes become aspect strings and nonsense is rejected", function (assert) {
    assert.strictEqual(aspectFromSize(1920, 1080), "1920 / 1080");
    assert.strictEqual(aspectFromSize(1080, 1440), "1080 / 1440");
    assert.strictEqual(aspectFromSize(0, 720), null);
    assert.strictEqual(aspectFromSize(5000, 100), null);
  });

  test("ratioOf falls back to 16:9 for unreadable values", function (assert) {
    assert.strictEqual(ratioOf("1080 / 1440"), 0.75);
    assert.strictEqual(ratioOf(""), 16 / 9);
    assert.strictEqual(ratioOf("0 / 0"), 16 / 9);
  });

  test("probes the original-ratio thumbnail once and caches the result", async function (assert) {
    const store = memoryStore();
    const requested = [];
    const probe = async (url) => {
      requested.push(url);
      return "1080 / 1440";
    };
    const first = await resolveYoutubeAspect("VmjeP5_vdsw", { store, probe });
    const second = await resolveYoutubeAspect("VmjeP5_vdsw", { store, probe });
    assert.strictEqual(first, "1080 / 1440");
    assert.strictEqual(second, "1080 / 1440");
    assert.deepEqual(requested, [
      "https://i.ytimg.com/vi/VmjeP5_vdsw/oar2.jpg",
    ]);
  });

  test("a failed probe resolves null and does not poison the cache", async function (assert) {
    const store = memoryStore();
    let calls = 0;
    const probe = async () => {
      calls++;
      return calls === 1 ? null : "1920 / 1080";
    };
    assert.strictEqual(
      await resolveYoutubeAspect("dQw4w9WgXcQ", { store, probe }),
      null
    );
    assert.strictEqual(
      await resolveYoutubeAspect("dQw4w9WgXcQ", { store, probe }),
      "1920 / 1080",
      "retries after a failure"
    );
  });

  test("ignores malformed ids without probing", async function (assert) {
    let called = false;
    const result = await resolveYoutubeAspect("../evil", {
      store: memoryStore(),
      probe: async () => {
        called = true;
        return null;
      },
    });
    assert.strictEqual(result, null);
    assert.false(called);
  });
});
