import { module, test } from "qunit";
import { YouTubePlayer } from "discourse/plugins/discourse-video-room/discourse/lib/video-player";

module("Unit | Lib | video-player", function () {
  test("YouTube adapter seek reaches the IFrame API wrapper", function (assert) {
    const calls = [];
    const adapter = Object.create(YouTubePlayer.prototype);
    adapter.player = { seek: (seconds) => calls.push(seconds) };
    adapter.seek(42.5);
    assert.deepEqual(calls, [42.5]);
  });
});
