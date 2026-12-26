import { module, test } from "qunit";
import DanmakuSession from "discourse/plugins/discourse-video-room/discourse/lib/danmaku-session";

module("Unit | Lib | danmaku-session", function () {
  test("deduplicates live echoes and inserts in deterministic order", function (assert) {
    const session = new DanmakuSession({ topicId: 10 });
    const received = [];
    session.listeners.add((row) => received.push(row.id));
    session.onMessage({ id: 3, at_ms: 50 });
    session.onMessage({ id: 1, at_ms: 0 });
    session.onMessage({ id: 2, at_ms: 50 });
    session.onMessage({ id: 2, at_ms: 50 });
    assert.deepEqual(
      session.rows.map((r) => r.id),
      [1, 2, 3]
    );
    assert.deepEqual(received, [3, 1, 2]);
    session.destroy();
    session.onMessage({ id: 4, at_ms: 60 });
    assert.strictEqual(
      session.rows.length,
      0,
      "destroyed session ignores late pushes"
    );
  });

  test("follows cursor pages inside a single dense minute", async function (assert) {
    const session = new DanmakuSession({ topicId: 10 });
    const calls = [];
    session.request = async (params) => {
      calls.push({ ...params });
      if (!params.after_id) {
        return {
          snapshot_id: 99,
          danmaku: [{ id: 1, at_ms: 60000 }],
          next_cursor: { id: 1, at_ms: 60000 },
        };
      }
      return {
        snapshot_id: 99,
        danmaku: [{ id: 2, at_ms: 60000 }],
        next_cursor: null,
      };
    };
    const rows = await session.fetchMinute(1, 99);
    assert.deepEqual(
      rows.map((r) => r.id),
      [1, 2]
    );
    assert.strictEqual(calls[1].after_id, 1);
    assert.strictEqual(calls[1].to_ms, 120000);
    assert.strictEqual(calls[1].snapshot_id, 99);
    session.destroy();
  });

  test("coalesces requests and ignores stale clip responses", async function (assert) {
    const session = new DanmakuSession({ topicId: 10 });
    let resolve;
    let count = 0;
    session.request = () => {
      count++;
      return new Promise((r) => {
        resolve = r;
      });
    };
    session.bucketCounts = new Map([[0, 1]]);
    const a = session.ensureMinute(0);
    const b = session.ensureMinute(0);
    session.setVideoIndex(1);
    resolve({ snapshot_id: 2, danmaku: [{ id: 1, at_ms: 0 }] });
    await Promise.all([a, b]);
    assert.strictEqual(count, 1);
    assert.strictEqual(session.rows.length, 0);
    assert.strictEqual(session.loadedMinutes.size, 0);
    session.destroy();
  });

  test("load takes one request and covers every minute when the clip is small", async function (assert) {
    const session = new DanmakuSession({ topicId: 10 });
    const calls = [];
    session.request = async (params) => {
      calls.push({ ...params });
      return {
        snapshot_id: 7,
        buckets: [
          { minute: 0, count: 2 },
          { minute: 3, count: 1 },
        ],
        danmaku: [
          { id: 5, at_ms: 180500 },
          { id: 2, at_ms: 10 },
          { id: 3, at_ms: 20 },
        ],
        next_cursor: null,
      };
    };
    await session.load();
    assert.strictEqual(calls.length, 1, "metadata and rows arrive together");
    assert.true(session.complete);
    assert.deepEqual(
      session.rows.map((r) => r.id),
      [2, 3, 5]
    );
    await session.ensureRange(0, 60000);
    await session.ensureRange(60000, 240000);
    assert.strictEqual(
      calls.length,
      1,
      "loaded and empty minutes never hit the server"
    );
    session.destroy();
  });

  test("a truncated first page only marks minutes before the cursor as complete", async function (assert) {
    const session = new DanmakuSession({ topicId: 10 });
    session.request = async () => ({
      snapshot_id: 9,
      buckets: [
        { minute: 0, count: 1 },
        { minute: 2, count: 900 },
      ],
      danmaku: [
        { id: 1, at_ms: 0 },
        { id: 2, at_ms: 120000 },
      ],
      next_cursor: { at_ms: 120000, id: 2 },
    });
    await session.load();
    assert.false(session.complete);
    assert.true(session.loadedMinutes.has(0));
    assert.false(
      session.loadedMinutes.has(2),
      "the cut minute is fetched again in full"
    );
    session.destroy();
  });

  test("range end is exclusive", async function (assert) {
    const session = new DanmakuSession({ topicId: 10 });
    const minutes = [];
    session.bucketCounts = new Map([
      [0, 1],
      [1, 1],
    ]);
    session.fetchMinute = async (minute) => {
      minutes.push(minute);
      return [];
    };
    await session.ensureRange(0, 60000);
    assert.deepEqual(minutes, [0], "[0, 60000) does not touch minute 1");
    session.destroy();
  });
});
