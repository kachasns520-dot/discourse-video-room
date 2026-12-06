import { module, test } from "qunit";
import videoSources from "discourse/plugins/discourse-video-room/discourse/lib/video-sources";

/**
 * 核心把 B 站渲成 <iframe class="bilibili-onebox" src="...bvid=BV...">，
 * BV 号在 src 的查询参数里，既没有 <a> 也没有 aside.onebox。
 *
 * 之前只认 <a href>，正式站那种 29 集 B 站合集帖一条都抽不出来，
 * 播放器因此不渲染，整帖只剩一堆静态 iframe（实测）。
 */
module("Unit | Lib | video-sources (bilibili iframe)", function () {
  test("从 iframe 的 src 里认出 BV 号", function (assert) {
    const html = `
      <p>01 某团 · 某曲<br>
      <iframe class="bilibili-onebox"
        src="https://player.bilibili.com/player.html?bvid=BV1fgyWzfE1F&amp;high_quality=1&amp;autoplay=0"
        scrolling="no" frameborder="no" width="100%" height="100%" allowfullscreen="true"></iframe></p>
    `;

    const found = videoSources(html);

    assert.strictEqual(found.length, 1, "抽出一条");
    assert.strictEqual(found[0].kind, "bilibili", "类型是 bilibili");
    assert.strictEqual(
      found[0].embed,
      "https://player.bilibili.com/player.html?bvid=BV1fgyWzfE1F&high_quality=1&autoplay=0",
      "沿用页面上这颗 iframe 的播放地址"
    );
  });

  test("多个 iframe 按出现顺序全收", function (assert) {
    const html = `
      <iframe class="bilibili-onebox" src="https://player.bilibili.com/player.html?bvid=BV1aaaaaaaaa"></iframe>
      <iframe class="bilibili-onebox" src="https://player.bilibili.com/player.html?bvid=BV1bbbbbbbbb"></iframe>
    `;

    const found = videoSources(html);

    assert.strictEqual(found.length, 2, "两条都收进来");
    assert.true(found[0].embed.includes("BV1aaaaaaaaa"), "第一条在前");
    assert.true(found[1].embed.includes("BV1bbbbbbbbb"), "第二条在后");
  });

  test("不是 bilibili 的 iframe 不收", function (assert) {
    const html = `<iframe src="https://www.youtube.com/embed/aaaaaaaaaaa"></iframe>`;

    assert.strictEqual(videoSources(html).length, 0, "不认识的 iframe 跳过");
  });
});
