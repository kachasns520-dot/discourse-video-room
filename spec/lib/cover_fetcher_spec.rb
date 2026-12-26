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
      meta =
        build_meta(
          kind: "bilibili",
          source_url: "https://www.bilibili.com/video/BV1xx411c7mD",
          cover_url: "/uploads/x.jpg",
        )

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

    it "把抓到的帖子封面挂到首楼，避免被清理" do
      meta = build_meta(kind: "bilibili", source_url: "https://www.bilibili.com/video/BV1xx411c7mD")
      post = topic.first_post || Fabricate(:post, topic:)
      fetcher = described_class.new(meta)
      allow(fetcher).to receive(:bilibili_pic).and_return("https://i0.hdslb.com/bfs/a.jpg")

      allow(fetcher).to receive(:upload).and_return("/uploads/default/original/2X/aa/a.jpg")

      expect(fetcher.fetch!).to eq("/uploads/default/original/2X/aa/a.jpg")
      expect(fetcher).to have_received(:upload).with("https://i0.hdslb.com/bfs/a.jpg", post: post)
    end
  end

  describe "bvid 解析" do
    it "从标准地址取出 BV 号" do
      meta = build_meta(kind: "bilibili", source_url: "https://www.bilibili.com/video/BV1fgyWzfE1F")
      fetcher = described_class.new(meta)

      allow(fetcher).to receive(:from_api).and_return(nil)
      allow(fetcher).to receive(:from_mobile_page).with("BV1fgyWzfE1F").and_return(
        "https://i0.hdslb.com/x.jpg",
      )

      expect(fetcher.send(:bilibili_pic, meta.source_url)).to eq("https://i0.hdslb.com/x.jpg")
    end
  end

  describe ".fetch_for_video!" do
    # 回归：这个方法以前根本不存在，后台任务每次 NoMethodError，
    # 封面只能靠人手动补。名字改了就会被这条挡住。
    it "方法存在，且给了 B 站地址时去接口拿封面" do
      expect(described_class).to respond_to(:fetch_for_video!)

      fetcher = described_class.new(nil)
      allow(described_class).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:bilibili_pic).and_return("https://i0.hdslb.com/bfs/a.jpg")
      allow(fetcher).to receive(:upload).and_return("/uploads/default/original/2X/aa/a.jpg")
      post = topic.first_post || Fabricate(:post, topic:)

      result =
        described_class.fetch_for_video!(
          kind: "bilibili",
          video_id: "https://player.bilibili.com/player.html?bvid=BV13jC3z5EL9&page=1",
          post: post,
        )

      expect(result).to eq("/uploads/default/original/2X/aa/a.jpg")
      expect(fetcher).to have_received(:upload).with(
        "https://i0.hdslb.com/bfs/a.jpg",
        key: "BV13jC3z5EL9",
        post: post,
      )
      expect(fetcher).to have_received(:bilibili_pic).with(
        "https://player.bilibili.com/player.html?bvid=BV13jC3z5EL9&page=1",
      )
    end

    it "本站上传的视频（file）没有外部封面，返回 nil 而不是报错" do
      expect(described_class.fetch_for_video!(kind: "file", video_id: "/uploads/x.mp4")).to be_nil
    end

    # 回归：B 站图片 CDN 带 Referer 返回 403，下载这一步必须不带。
    it "下载图片时不发 Referer，并走安全下载器与域名白名单" do
      fetcher = described_class.new(nil)
      image = "\xFF\xD8\xFF".b + ("x" * 2048)
      captured = nil
      allow(VideoRoom::SafeHttp).to receive(:get) do |_url, **options|
        captured = options
        VideoRoom::SafeHttp::Response.new(
          status: 200,
          content_type: "image/jpeg",
          content_encoding: nil,
          body: image,
        )
      end

      expect(fetcher.send(:http_get_binary, "https://i0.hdslb.com/bfs/a.jpg")).to eq(image)
      expect(captured[:allowed_hosts]).to include("hdslb.com")
      expect(captured[:referer]).to be_nil
      expect(captured[:max_bytes]).to eq(described_class::MAX_BYTES)
    end

    it "下载内容不是图片（没有图片魔数）时不保存" do
      fetcher = described_class.new(nil)
      html = "<html>" + ("x" * 2048)
      allow(VideoRoom::SafeHttp).to receive(:get).and_return(
        VideoRoom::SafeHttp::Response.new(
          status: 200,
          content_type: "text/html",
          content_encoding: nil,
          body: html,
        ),
      )

      expect(fetcher.send(:http_get_binary, "https://i0.hdslb.com/x.jpg")).to be_nil
    end

    it "内网地址不会被请求（安全下载器拦截）" do
      fetcher = described_class.new(nil)

      expect(fetcher.send(:http_get_binary, "http://169.254.169.254/latest/meta-data/")).to be_nil
      expect(fetcher.send(:http_get, "http://127.0.0.1:9/x", ua: "ua")).to be_nil
    end
  end
end
