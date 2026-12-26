# frozen_string_literal: true

RSpec.describe VideoRoom::TopicMetaParser do
  describe ".parse" do
    it "认不出视频时返回 nil" do
      expect(described_class.parse("<p>纯文字</p>")).to be_nil
      expect(described_class.parse("")).to be_nil
      expect(described_class.parse(nil)).to be_nil
    end

    it "从 youtube-onebox 算出封面" do
      cooked = <<~HTML
        <div class="youtube-onebox lazy-video-container" data-video-id="dQw4w9WgXcQ" data-provider-name="youtube">
          <a href="https://www.youtube.com/watch?v=dQw4w9WgXcQ">看这个</a>
        </div>
      HTML

      result = described_class.parse(cooked)

      expect(result.kind).to eq("youtube")
      expect(result.cover_url).to eq("https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")
      expect(result.source_url).to include("dQw4w9WgXcQ")
    end

    it "站内视频优先取 poster" do
      cooked = <<~HTML
        <div class="video-placeholder-container" data-video-src="/uploads/a.mp4" data-video-thumbnail="/uploads/a.jpeg">
        </div>
      HTML

      result = described_class.parse(cooked)

      expect(result.kind).to eq("file")
      expect(result.cover_url).to eq("/uploads/a.jpeg")
      expect(result.source_url).to eq("/uploads/a.mp4")
    end

    it "站内视频没有海报时封面为 nil，但来源仍然记下" do
      cooked = '<div class="video-placeholder-container" data-video-src="/uploads/b.mp4"></div>'

      result = described_class.parse(cooked)

      expect(result.kind).to eq("file")
      expect(result.cover_url).to be_nil
      expect(result.source_url).to eq("/uploads/b.mp4")
    end

    it "从普通 <video> 标签取地址" do
      cooked = '<video src="/uploads/c.webm" poster="/uploads/c.jpg"></video>'

      result = described_class.parse(cooked)

      expect(result.kind).to eq("file")
      expect(result.cover_url).to eq("/uploads/c.jpg")
      expect(result.source_url).to eq("/uploads/c.webm")
    end

    it "从 <video><source> 取地址" do
      cooked = '<video><source src="/uploads/d.mp4"></video>'

      result = described_class.parse(cooked)

      expect(result.kind).to eq("file")
      expect(result.source_url).to eq("/uploads/d.mp4")
    end

    it "识别 B 站 BV 号" do
      cooked = '<p><a href="https://www.bilibili.com/video/BV1xx411c7mD">B 站</a></p>'

      result = described_class.parse(cooked)

      expect(result.kind).to eq("bilibili")
      expect(result.source_url).to include("BV1xx411c7mD")
      expect(result.cover_url).to be_nil
    end

    it "识别 iframe 形态的 B 站 onebox（BV 号在 src 参数里）" do
      cooked = <<~HTML
        <p>01 某团 · 某曲<br>
        <iframe class="bilibili-onebox" src="https://player.bilibili.com/player.html?bvid=BV1fgyWzfE1F&amp;high_quality=1"></iframe></p>
      HTML

      result = described_class.parse(cooked)

      expect(result.kind).to eq("bilibili")
      expect(result.source_url).to include("BV1fgyWzfE1F")
    end

    it "识别 B 站 av 号" do
      cooked = '<p><a href="https://www.bilibili.com/video/av170001">旧地址</a></p>'

      result = described_class.parse(cooked)

      expect(result.kind).to eq("bilibili")
      expect(result.source_url).to include("av170001")
    end

    it "不是媒体文件的链接不算视频" do
      expect(described_class.parse('<p><a href="/t/other/123">别的帖子</a></p>')).to be_nil
    end

    it "外站视频地址不在白名单里时不算视频" do
      cooked = '<video><source src="https://evil.example/x.mp4"></video>'
      expect(described_class.parse(cooked)).to be_nil
    end

    it "白名单里的外站视频地址可以识别" do
      SiteSetting.video_room_allowed_video_hosts = "media.example.com"
      cooked = '<video><source src="https://media.example.com/x.mp4"></video>'

      result = described_class.parse(cooked)

      expect(result.kind).to eq("file")
      expect(result.source_url).to eq("https://media.example.com/x.mp4")
    end

    it "外站 poster 不会被当成封面，但仍能识别视频" do
      cooked = '<video poster="http://127.0.0.1:9/ssrf.jpg"><source src="/uploads/e.mp4"></video>'

      result = described_class.parse(cooked)

      expect(result.kind).to eq("file")
      expect(result.cover_url).to be_nil
      expect(result.source_url).to eq("/uploads/e.mp4")
    end

    it "站内绝对地址的 poster 可以当封面" do
      cooked =
        "<video poster=\"#{Discourse.base_url}/uploads/e.jpg\"><source src=\"/uploads/e.mp4\"></video>"

      result = described_class.parse(cooked)

      expect(result.cover_url).to eq("#{Discourse.base_url}/uploads/e.jpg")
    end
  end

  describe ".sync!" do
    fab!(:topic)

    it "把解析结果落库" do
      cooked = '<div class="youtube-onebox" data-video-id="abc12345678"></div>'

      meta = described_class.sync!(topic, cooked)

      expect(meta.source_kind).to eq("youtube")
      expect(meta.cover_url).to include("abc12345678")
      expect(meta.parsed_at).to be_present
    end

    it "重复同步不会产生第二行" do
      cooked = '<div class="youtube-onebox" data-video-id="abc12345678"></div>'

      described_class.sync!(topic, cooked)
      described_class.sync!(topic, cooked)

      expect(VideoRoom::TopicMeta.where(topic_id: topic.id).count).to eq(1)
    end

    it "重新同步不会冲掉已经回传的时长" do
      meta =
        described_class.sync!(
          topic,
          '<div class="video-placeholder-container" data-video-src="/a.mp4"></div>',
        )
      meta.update!(duration_ms: 331_000)

      described_class.sync!(
        topic,
        '<div class="video-placeholder-container" data-video-src="/a.mp4"></div>',
      )

      expect(meta.reload.duration_ms).to eq(331_000)
    end

    it "解析失败不抛异常" do
      allow(Discourse::Utils).to receive(:execute_command).and_raise(StandardError)

      expect { described_class.sync!(topic, "<p>x</p>") }.not_to raise_error
    end
  end
end
