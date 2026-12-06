# frozen_string_literal: true

RSpec.describe VideoRoom::CoverFetcher do
  fab!(:topic)

  def build_meta(kind:, source_url:, cover_url: nil)
    VideoRoom::TopicMeta.create!(
      topic_id: topic.id,
      source_kind: kind,
      source_url: source_url,
      cover_url: cover_url,
      parsed_at: Time.zone.now,
    )
  end

  describe ".fetch!" do
    it "已有封面时直接返回，不再抓" do
      meta = build_meta(kind: "bilibili", source_url: "https://www.bilibili.com/video/BV1xx411c7mD", cover_url: "/uploads/x.jpg")

      expect(described_class.fetch!(meta)).to eq("/uploads/x.jpg")
    end

    it "YouTube 用固定的 hqdefault 地址" do
      meta = build_meta(kind: "youtube", source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")

      allow(described_class).to receive(:new).and_call_original
      fetcher = described_class.new(meta)
      expect(fetcher.send(:youtube_pic, meta.source_url)).to eq(
        "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg",
      )
    end

    it "站内视频不抓封面" do
      meta = build_meta(kind: "file", source_url: "/uploads/a.mp4")

      expect(described_class.fetch!(meta)).to be_nil
    end

    it "网络失败时返回 nil，不抛异常" do
      meta = build_meta(kind: "bilibili", source_url: "https://www.bilibili.com/video/BV1xx411c7mD")

      allow_any_instance_of(described_class).to receive(:http_get).and_return(nil)
      allow_any_instance_of(described_class).to receive(:http_get_binary).and_return(nil)

      expect { described_class.fetch!(meta) }.not_to raise_error
      expect(described_class.fetch!(meta)).to be_nil
    end
  end

  describe "bvid 解析" do
    it "从标准地址取出 BV 号" do
      meta = build_meta(kind: "bilibili", source_url: "https://www.bilibili.com/video/BV1fgyWzfE1F")
      fetcher = described_class.new(meta)

      allow(fetcher).to receive(:from_api).and_return(nil)
      allow(fetcher).to receive(:from_mobile_page).with("BV1fgyWzfE1F").and_return("https://i0.hdslb.com/x.jpg")

      expect(fetcher.send(:bilibili_pic, meta.source_url)).to eq("https://i0.hdslb.com/x.jpg")
    end
  end
end
