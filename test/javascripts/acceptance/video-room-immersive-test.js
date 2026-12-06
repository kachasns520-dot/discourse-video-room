import { click, triggerKeyEvent, visit } from "@ember/test-helpers";
import { test } from "qunit";
import { acceptance, exists } from "discourse/tests/helpers/qunit-helpers";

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

  test("沉浸式页面能打开", async function (assert) {
    await visit("/video-room/immersive?topic=1");
    assert.true(exists(".vr-immersive"), "整屏容器在");
  });

  test("右侧互动栏的按钮都画了图标", async function (assert) {
    await visit("/video-room/immersive?topic=1");

    const actions = [...document.querySelectorAll(".vr-immersive__action")];
    assert.strictEqual(
      actions.filter((el) => !el.querySelector("svg")).length,
      0,
      `每个互动按钮都有图标（共 ${actions.length} 个）`
    );
  });

  test("合集条目的标题不设行数上限", async function (assert) {
    await visit("/video-room/immersive?topic=1");

    const title = document.querySelector(".vr-immersive__episode-title");

    assert.strictEqual(
      title ? getComputedStyle(title).webkitLineClamp : "none",
      "none",
      "长标题（80-100 字）必须能看全，不能被 clamp 切掉"
    );
  });

  test("Esc 能关掉弹幕面板", async function (assert) {
    await visit("/video-room/immersive?topic=1");

    await click(".vr-immersive__action");
    assert.true(exists(".vr-immersive.is-dm-open"), "点弹幕把面板打开了");

    await triggerKeyEvent(document, "keydown", "Escape");
    assert.false(exists(".vr-immersive.is-dm-open"), "Esc 把面板关掉了");
  });
});
