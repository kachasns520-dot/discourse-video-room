import { module, test } from "qunit";
import videoSources from "discourse/plugins/discourse-video-room/discourse/lib/video-sources";

module("Unit | Lib | video-sources", function () {
  test("recognises an in-site uploaded video", function (assert) {
    const html =
      '<div class="video-placeholder-container" data-video-src="/uploads/default/abc.mp4"></div>';
    const found = videoSources(html);
    assert.strictEqual(found.length, 1, "one video found");
    assert.strictEqual(found[0].kind, "file", "kind is file");
    assert.true(found[0].src.includes("abc.mp4"), "src points at the upload");
  });

  test("recognises a direct <video><source src>", function (assert) {
    const html =
      '<video controls><source src="/uploads/default/clip.m3u8" type="application/vnd.apple.mpegurl"></video>';
    const found = videoSources(html);
    assert.strictEqual(found.length, 1, "one video found");
    assert.strictEqual(found[0].kind, "file", "m3u8 is still a file source");
    assert.true(found[0].src.includes("clip.m3u8"));
  });

  test("recognises a B站 onebox and strips the site suffix from the title", function (assert) {
    const html = `
      <aside class="onebox allowlistedgeneric">
        <article class="onebox-body">
          <div class="aspect-image"><img src="//example.com/cover.jpg"></div>
          <h3><a href="https://www.bilibili.com/video/BV1aUsH6jEAV/">Cat video_哔哩哔哩_bilibili</a></h3>
        </article>
      </aside>`;
    const found = videoSources(html);
    assert.strictEqual(found.length, 1, "one bilibili video");
    assert.strictEqual(found[0].kind, "bilibili");
    assert.true(
      found[0].embed.includes("BV1aUsH6jEAV"),
      "embed carries the bvid"
    );
    assert.strictEqual(found[0].title, "Cat video", "site suffix removed");
  });

  test("ignores a post with no video", function (assert) {
    assert.strictEqual(videoSources("<p>just text</p>").length, 0);
  });

  test("keeps the order and does not duplicate the same clip", function (assert) {
    const html = `
      <div class="video-placeholder-container" data-video-src="/uploads/a.mp4"></div>
      <a href="https://www.bilibili.com/video/BV1aUsH6jEAV/">x</a>
      <a href="https://www.bilibili.com/video/BV1aUsH6jEAV/">same one again</a>`;
    const found = videoSources(html);
    assert.strictEqual(found.length, 2, "two distinct clips");
    assert.strictEqual(found[0].kind, "file");
    assert.strictEqual(found[1].kind, "bilibili");
  });
});

module("Unit | Lib | video-sources allowlist", function () {
  test("external file nodes require an exact allowed host, embeds are unaffected", function (assert) {
    const html =
      '<video src="https://media.example.com/a.m3u8"></video><div class="video-placeholder-container" data-video-src="https://other.example.com/a.mp4"></div><a href="https://www.bilibili.com/video/BV1aUsH6jEAV/">bili</a>';
    assert.deepEqual(
      videoSources(html).map((r) => r.kind),
      ["bilibili"]
    );
    assert.deepEqual(
      videoSources(html, "media.example.com").map((r) => r.kind),
      ["file", "bilibili"]
    );
    assert.strictEqual(
      videoSources(html, "example.com").length,
      1,
      "parent domain is not an implicit wildcard"
    );
  });

  test("schemes and credentials cannot bypass the host allowlist", function (assert) {
    for (const src of [
      "java" + "script:alert(1)",
      "data:video/mp4,x",
      "https://user@media.example.com/a.mp4",
      "https://media.example.com.evil/a.mp4",
    ]) {
      assert.strictEqual(
        videoSources(`<video src="${src}"></video>`, "media.example.com")
          .length,
        0,
        src
      );
    }
    assert.strictEqual(
      videoSources(
        '<video src="https://MEDIA.example.com.:8443/a.mp4"></video>',
        "media.example.com"
      ).length,
      1
    );
    assert.strictEqual(
      videoSources('<video src="/uploads/a.mp4"></video>').length,
      1,
      "same-origin files need no external permission"
    );
  });
});
