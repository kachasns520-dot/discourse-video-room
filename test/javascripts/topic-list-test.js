import { module, test } from "qunit";
import mapTopics, {
  isVideoTopic,
} from "discourse/plugins/discourse-video-room/discourse/lib/topic-list";

module("Unit | Lib | topic-list", function () {
  const meta = (kind) => ({ cover_url: null, duration_seconds: 60, kind });

  test("isVideoTopic drops category definition topics and topics without video data", function (assert) {
    assert.true(isVideoTopic({ video_room_meta: meta("youtube") }));
    assert.true(
      isVideoTopic({
        video_room_meta: meta(null),
        video_room_episodes: [{ kind: "file" }],
      })
    );
    assert.false(isVideoTopic({ video_room_meta: meta(null) }));
    assert.false(
      isVideoTopic({ video_room_meta: meta(null), video_room_episodes: [] })
    );
    assert.false(isVideoTopic(null));
  });

  test("mapTopics filters out topics without meta.kind or episodes", function (assert) {
    const payload = {
      users: [{ id: 1, username: "u" }],
      topic_list: {
        topics: [
          {
            id: 7,
            title: "About the 视频 category",
            video_room_meta: meta(null),
            video_room_episodes: [],
          },
          {
            id: 295,
            title: "NMIXX",
            video_room_meta: meta("youtube"),
            posters: [{ user_id: 1 }],
          },
        ],
      },
    };

    const topics = mapTopics(payload);

    assert.deepEqual(
      topics.map((t) => t.id),
      [295]
    );
  });
});
