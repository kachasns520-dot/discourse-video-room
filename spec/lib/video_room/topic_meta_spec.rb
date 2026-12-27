# frozen_string_literal: true

require "rails_helper"

RSpec.describe VideoRoom::TopicMeta do
  fab!(:topic)

  let(:cooked) { <<~HTML }
      <p>2026 AAA 两晚舞台合集</p>
      <p class="kpv-source-line"><iframe class="bilibili-onebox" src="https://player.bilibili.com/player.html?bvid=BV1rTkez9EGX"></iframe></p>
      <div class="bilibili-onebox-placeholder" data-bilibili-player="https://player.bilibili.com/player.html?bvid=BV1rTkez9EGX"><a href="https://www.bilibili.com/video/BV1rTkez9EGX">开场舞台</a></div>
      <div class="youtube-onebox lazy-video-container" data-video-id="abc"><img src="https://i.ytimg.com/vi/abc/hqdefault.jpg"></div>
      <p>第二天：<a href="https://example.com/lineup">阵容</a></p>
      <p><img src="/uploads/lineup.jpg"></p>
    HTML

  let!(:first_post) do
    post = Fabricate(:post, topic: topic, post_number: 1)
    post.update_columns(cooked: cooked)
    post
  end

  it "剥掉视频页重复的媒体节点，保留说明文字、链接与图片" do
    body = described_class.body_for(first_post)

    expect(body).to include("2026 AAA 两晚舞台合集")
    expect(body).to include("https://example.com/lineup")
    expect(body).to include("/uploads/lineup.jpg")
    expect(body).not_to include("player.bilibili.com")
    expect(body).not_to include("bilibili-onebox")
    expect(body).not_to include("youtube-onebox")
    expect(body).not_to include("kpv-source-line")
  end

  it "传 Topic 或 nil 也能工作" do
    expect(described_class.body_for(topic)).to include("2026 AAA 两晚舞台合集")
    expect(described_class.body_for(topic)).not_to include("player.bilibili.com")
    expect(described_class.body_for(nil)).to be_nil
  end
end
