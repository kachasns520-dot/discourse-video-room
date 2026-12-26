import { click, triggerKeyEvent, visit } from "@ember/test-helpers";
import { test } from "qunit";
import { acceptance, exists } from "discourse/tests/helpers/qunit-helpers";

const USER = {
  id: 1,
  username: "user1",
  name: "User 1",
  avatar_template: "/letter_avatar_proxy/v4/letter/u/ea9ded/{size}.png",
};

const EPISODES = [
  {
    kind: "youtube",
    video_id: "dQw4w9WgXcQ",
    title: "第一集：这是一个非常非常长的标题，用来验证合集条目不会被切成两行",
    cover: null,
    duration_seconds: 60,
  },
  {
    kind: "youtube",
    video_id: "abc12345678",
    title: "第二集",
    cover: null,
    duration_seconds: 60,
  },
];

const TOPIC_LIST = {
  users: [USER],
  topic_list: {
    topics: [
      {
        id: 1,
        slug: "video-1",
        title: "视频一",
        category_id: 1,
        posters: [{ user_id: 1, description: "Original Poster" }],
        video_room_meta: {
          cover_url: null,
          duration_seconds: 60,
          kind: "youtube",
        },
        video_room_episodes: EPISODES,
      },
    ],
  },
};

const TOPIC = {
  id: 1,
  slug: "video-1",
  title: "视频一",
  posts_count: 2,
  views: 12,
  created_at: "2026-01-01T00:00:00.000Z",
  post_stream: {
    posts: [
      {
        id: 1,
        post_number: 1,
        cooked: "<p>视频</p>",
        actions_summary: [{ id: 2, count: 3, acted: false }],
        bookmarked: false,
        username: USER.username,
        name: USER.name,
        avatar_template: USER.avatar_template,
        created_at: "2026-01-01T00:00:00.000Z",
      },
    ],
  },
  details: { created_by: USER, can_create_post: true },
  video_room_episodes: EPISODES,
  video_room_body: "<p>视频</p>",
  video_room_meta: {
    cover_url: null,
    duration_seconds: 60,
    kind: "youtube",
  },
};

/**
 * 沉浸式页的验收测试。
 *
 * 之前完全没有这一层：改完只能靠肉眼看，
 * 所以「标题被截成一行」「Esc 退不出面板」都是上线后才发现。
 *
 * 只验用户真正会遇到的事：页面能开、控件都在、长标题能看全、能退出来。
 * 播放器依赖外站 iframe，不在这里测。
 */
acceptance("Video Room | immersive", function (needs) {
  needs.settings({ video_room_enabled: true, video_room_category: 1 });
  needs.user();
  needs.pretender((server, helper) => {
    server.get("/c/bug/1.json", () => helper.response(200, TOPIC_LIST));
    server.get("/c/1.json", () => helper.response(200, TOPIC_LIST));
    server.get("/t/1.json", () => helper.response(200, TOPIC));
    server.get("/video-room/danmaku/1/0.json", () =>
      helper.response(200, {
        danmaku: [],
        mine: [],
        buckets: [],
        snapshot_id: 0,
        next_cursor: null,
        can_send: true,
        can_color: false,
        max_length: 100,
        colors: ["#ffffff"],
        free_color: "#ffffff",
        undo_window_seconds: 300,
      })
    );
  });

  test("沉浸式页面能打开", async function (assert) {
    await visit("/video-room/immersive?topic=1");
    assert.true(exists(".vr-immersive"), "整屏容器在");
  });

  test("右侧互动栏的按钮都画了图标", async function (assert) {
    await visit("/video-room/immersive?topic=1");

    const actions = [...document.querySelectorAll(".vr-immersive__action")];
    assert.true(actions.length > 0, "互动栏有按钮");
    assert.strictEqual(
      actions.filter((el) => !el.querySelector("svg")).length,
      0,
      `每个互动按钮都有图标（共 ${actions.length} 个）`
    );
  });

  test("合集条目的标题不设行数上限", async function (assert) {
    await visit("/video-room/immersive?topic=1");
    await click(".vr-immersive__collection");

    const title = document.querySelector(".vr-immersive__episode-title");

    assert.true(Boolean(title), "合集抽屉打开了");
    assert.strictEqual(
      getComputedStyle(title).webkitLineClamp,
      "none",
      "长标题（80-100 字）必须能看全，不能被 clamp 切掉"
    );
  });

  test("Esc 能关掉弹幕面板", async function (assert) {
    await visit("/video-room/immersive?topic=1");

    const actions = [...document.querySelectorAll(".vr-immersive__action")];
    await click(actions[actions.length - 1]);
    assert.true(exists(".vr-immersive.is-dm-open"), "点弹幕把面板打开了");

    await triggerKeyEvent(document, "keydown", "Escape");
    assert.false(exists(".vr-immersive.is-dm-open"), "Esc 把面板关掉了");
  });
});
