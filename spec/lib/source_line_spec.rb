# frozen_string_literal: true

RSpec.describe VideoRoom::SourceLine do
  def fragment(html)
    Nokogiri::HTML5.fragment(html)
  end

  def marked(doc)
    doc.css(".kpv-source-line").map { |node| node.text.squeeze(" ").strip }
  end

  describe ".mark!" do
    it "整段只有一条裸地址的段落会被标记" do
      doc = fragment(<<~HTML)
        <p>说明文字</p>
        <p>https://example.com/video/master.m3u8</p>
      HTML

      described_class.mark!(doc)

      expect(marked(doc)).to eq(["https://example.com/video/master.m3u8"])
    end

    it "带说明文字的段落一个字都不动" do
      doc = fragment(<<~HTML)
        <p>第一集 https://example.com/a.mp4</p>
      HTML

      described_class.mark!(doc)

      expect(marked(doc)).to be_empty
    end

    it "整段只有一条视频链接的段落会被标记" do
      doc = fragment(<<~HTML)
        <p><a href="https://example.com/a.mp4">https://example.com/a.mp4</a></p>
      HTML

      described_class.mark!(doc)

      expect(marked(doc)).not_to be_empty
    end

    it "非视频地址的纯链接段落不标记" do
      doc = fragment(<<~HTML)
        <p>https://example.com/article</p>
      HTML

      described_class.mark!(doc)

      expect(marked(doc)).to be_empty
    end

    it "带播放器节点的段落会被标记（正文里不该再画一遍）" do
      doc = fragment(<<~HTML)
        <div class="onebox video-onebox">
          <video controls><source src="/uploads/a.mp4"></video>
        </div>
      HTML

      described_class.mark!(doc)

      expect(marked(doc)).not_to be_empty
    end

    it "已经是标记过的不重复加" do
      doc = fragment('<p class="kpv-source-line">https://example.com/a.mp4</p>')

      described_class.mark!(doc)

      expect(doc.at_css("p")["class"].split.count("kpv-source-line")).to eq(1)
    end

    it "nil 文档不抛错" do
      expect { described_class.mark!(nil) }.not_to raise_error
    end
  end
end
