import { module, test } from "qunit";
import {
  DanmakuSnapshot,
  insertRow,
} from "discourse/plugins/discourse-video-room/discourse/lib/danmaku-data";

module("Unit | Lib | danmaku-data", function () {
  test("binary insertion orders equal timestamps by id and ignores duplicate echoes", function (assert) {
    const rows = [
      { id: 2, at_ms: 10 },
      { id: 4, at_ms: 10 },
    ];
    insertRow(rows, { id: 3, at_ms: 10 });
    insertRow(rows, { id: 1, at_ms: 0 });
    assert.false(insertRow(rows, { id: 3, at_ms: 10 }));
    assert.deepEqual(
      rows.map((r) => r.id),
      [1, 2, 3, 4]
    );
  });

  test("sparse buckets locate rows without materializing the whole list", async function (assert) {
    const calls = [];
    const snapshot = new DanmakuSnapshot(
      {
        snapshot_id: 99,
        buckets: [
          { minute: 0, count: 2000 },
          { minute: 8, count: 2 },
        ],
      },
      async (minute, id) => {
        calls.push([minute, id]);
        return [
          { id: 90, at_ms: 480000 },
          { id: 91, at_ms: 480100 },
        ];
      }
    );
    assert.strictEqual(snapshot.total, 2002);
    assert.strictEqual(snapshot.indexAt(480000), 2000);
    assert.strictEqual(snapshot.rowAt(2000), undefined);
    await Promise.all([
      snapshot.ensureWindow(2000, 2002),
      snapshot.ensureWindow(2000, 2002),
    ]);
    assert.deepEqual(
      calls,
      [[8, 99]],
      "one minute request with the fixed snapshot watermark"
    );
    assert.strictEqual(snapshot.rowAt(2001).id, 91);
    assert.strictEqual(snapshot.indexAt(480050), 2001);
  });

  test("a failed minute request is retried once internally", async function (assert) {
    let calls = 0;
    const snapshot = new DanmakuSnapshot(
      { snapshot_id: 2, buckets: [{ minute: 0, count: 1 }] },
      async () => {
        if (++calls === 1) {
          throw new Error("network");
        }
        return [{ id: 1, at_ms: 0 }];
      }
    );
    await snapshot.ensureWindow(0, 1);
    assert.strictEqual(calls, 2);
    assert.strictEqual(snapshot.rowAt(0).id, 1);
  });

  test("a minute request that keeps failing rejects after two attempts", async function (assert) {
    let calls = 0;
    const snapshot = new DanmakuSnapshot(
      { snapshot_id: 2, buckets: [{ minute: 0, count: 1 }] },
      async () => {
        calls++;
        throw new Error("network");
      }
    );
    await assert.rejects(snapshot.ensureWindow(0, 1));
    assert.strictEqual(calls, 2);
  });
});
