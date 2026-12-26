import { module, test } from "qunit";
import {
  fontScaleOf,
  parseKeywords,
  rowBlocked,
} from "discourse/plugins/discourse-video-room/discourse/lib/danmaku-prefs";

module("Unit | Lib | danmaku-prefs", function () {
  const prefs = (extra = {}) => ({
    showScroll: true,
    showTop: true,
    showBottom: true,
    showColor: true,
    keyword: "",
    blockedUsers: [],
    ...extra,
  });

  test("filters by type, colour, keyword and blocked sender", function (assert) {
    assert.true(
      rowBlocked({ style: "top", body: "hi" }, prefs({ showTop: false })),
      "top danmaku hidden"
    );
    assert.false(rowBlocked({ style: "top", body: "hi" }, prefs()));
    assert.true(
      rowBlocked(
        { style: "scroll", body: "hi", color: "#ff5722" },
        prefs({ showColor: false })
      ),
      "coloured danmaku hidden"
    );
    assert.false(
      rowBlocked(
        { style: "scroll", body: "hi", color: "#ffffff" },
        prefs({ showColor: false })
      ),
      "white danmaku still shown"
    );
    assert.true(
      rowBlocked(
        { style: "scroll", body: "Hello World" },
        prefs({ keyword: "world" })
      ),
      "keyword match hidden"
    );
    assert.true(
      rowBlocked(
        { style: "scroll", body: "hi", username: "spammer" },
        prefs({ blockedUsers: ["spammer"] })
      ),
      "blocked sender hidden"
    );
  });

  test("parses keywords separated by commas or spaces", function (assert) {
    assert.deepEqual(parseKeywords(" spam，广告, bad  word "), [
      "spam",
      "广告",
      "bad",
      "word",
    ]);
  });

  test("maps font presets to scale factors", function (assert) {
    assert.strictEqual(fontScaleOf("small"), 0.85);
    assert.strictEqual(fontScaleOf("medium"), 1);
    assert.strictEqual(fontScaleOf("large"), 1.2);
    assert.strictEqual(fontScaleOf("unknown"), 1);
  });
});
