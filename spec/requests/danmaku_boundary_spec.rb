# frozen_string_literal: true

require "rails_helper"

# 这一组补的是「列表侧」的边界，之前那份只覆盖了发/删/举报：
# 分类白名单、插件开关、看不见的帖、已删除的弹幕不该出现。
RSpec.describe VideoRoom::DanmakuController do
  fab!(:user) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, category: category) }

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    SiteSetting.video_room_danmaku_min_trust_level = 1
    SiteSetting.video_room_danmaku_categories = ""
    SiteSetting.video_room_danmaku_rate_limit = 10
    SiteSetting.video_room_danmaku_colored_groups = ""
  end

  def make_danmaku(attrs = {})
    VideoRoom::Danmaku.create!(
      {
        topic_id: topic.id,
        video_index: 0,
        user_id: user.id,
        body: "hello",
        at_ms: 0,
        style: 0,
        color: "#ffffff",
      }.merge(attrs),
    )
  end

  describe "读列表" do
    it "软删过的弹幕不再出现在列表里" do
      row = make_danmaku
      row.trash!

      get "/video-room/danmaku/#{topic.id}/0.json"
      expect(response.status).to eq(200)
      expect(response.parsed_body["danmaku"]).to eq([])
    end

    it "弹幕关闭时接口直接 404" do
      SiteSetting.video_room_danmaku_enabled = false
      get "/video-room/danmaku/#{topic.id}/0.json"
      expect(response.status).to eq(404)
    end

    it "帖子不可见时返回 404" do
      private_category = Fabricate(:private_category, group: Fabricate(:group))
      private_topic = Fabricate(:topic, category: private_category)

      get "/video-room/danmaku/#{private_topic.id}/0.json"
      expect(response.status).to eq(404)
    end
  end

  describe "发弹幕 · 分类白名单" do
    it "分类不在白名单里就拒绝" do
      other = Fabricate(:category)
      SiteSetting.video_room_danmaku_categories = other.id.to_s
      sign_in(user)

      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "hi",
             at_ms: 0,
             style: "scroll",
             color: "#ffffff",
           }
      expect(response.status).to eq(403)
      expect(VideoRoom::Danmaku.count).to eq(0)
    end

    it "分类在白名单里就放行" do
      SiteSetting.video_room_danmaku_categories = category.id.to_s
      sign_in(user)

      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "hi",
             at_ms: 0,
             style: "scroll",
             color: "#ffffff",
           }
      expect(response.status).to eq(201)
      expect(VideoRoom::Danmaku.count).to eq(1)
    end
  end

  describe "发弹幕 · 内容校验" do
    it "空内容被拒" do
      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "   ",
             at_ms: 0,
             style: "scroll",
           }
      expect(response.status).to eq(422)
      expect(VideoRoom::Danmaku.count).to eq(0)
    end

    it "超长内容被拒" do
      SiteSetting.video_room_danmaku_max_length = 10
      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "x" * 50,
             at_ms: 0,
             style: "scroll",
           }
      expect(response.status).to eq(422)
      expect(VideoRoom::Danmaku.count).to eq(0)
    end

    it "白名单群组里的用户能用彩色" do
      group = Fabricate(:group)
      group.add(user)
      SiteSetting.video_room_danmaku_colored_groups = group.name
      sign_in(user)

      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "color",
             at_ms: 0,
             style: "scroll",
             color: "#ff5722",
           }
      expect(VideoRoom::Danmaku.last.color).to eq("#ff5722")
    end
  end

  describe "举报进审核队列" do
    it "举报后审核项带得上原弹幕内容" do
      row = make_danmaku(body: "不太友好的话")
      other = Fabricate(:user)
      sign_in(other)

      post "/video-room/danmaku/#{topic.id}/0/#{row.id}/flag.json",
           params: { reason: "spam" }

      expect(response.status).to eq(200)
      reviewable = ReviewableVideoRoomDanmaku.last
      expect(reviewable.target).to eq(row)
      expect(reviewable.payload["danmaku_body"]).to eq("不太友好的话")
      expect(reviewable.payload["reason"]).to eq("spam")
    end
  end
end
