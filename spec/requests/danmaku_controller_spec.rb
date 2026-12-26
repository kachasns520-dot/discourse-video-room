# frozen_string_literal: true

require "rails_helper"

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

  describe "#index" do
    it "returns an empty list for a fresh clip" do
      get "/video-room/danmaku/#{topic.id}/0.json"
      expect(response.status).to eq(200)
      expect(response.parsed_body["danmaku"]).to eq([])
      expect(response.parsed_body["can_send"]).to eq(false)
    end

    it "hides the endpoint when the plugin setting is off" do
      SiteSetting.video_room_enabled = false
      get "/video-room/danmaku/#{topic.id}/0.json"
      expect(response.status).to eq(404)
    end

    it "does not leak danmaku from another clip" do
      VideoRoom::Danmaku.create!(
        topic_id: topic.id,
        video_index: 1,
        user_id: user.id,
        body: "第二集",
        at_ms: 100,
        style: 0,
        color: "#ffffff",
      )

      get "/video-room/danmaku/#{topic.id}/0.json"
      expect(response.parsed_body["danmaku"]).to eq([])
    end
  end

  describe "#create" do
    it "requires login" do
      post "/video-room/danmaku/#{topic.id}/0.json", params: { body: "hi", at_ms: 0 }
      expect(response.status).to eq(403)
    end

    it "rejects a user below the trust level setting" do
      low = Fabricate(:user, trust_level: TrustLevel[0])
      SiteSetting.video_room_danmaku_min_trust_level = 1
      sign_in(low)

      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "hi",
             at_ms: 0,
             style: "scroll",
             color: "#ffffff",
           }
      expect(response.status).to eq(403)
    end

    it "creates a danmaku for an allowed user" do
      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "hello",
             at_ms: 1200,
             style: "top",
             color: "#ffffff",
           }

      expect(response.status).to eq(201)
      row = VideoRoom::Danmaku.last
      expect(row.body).to eq("hello")
      expect(row.style).to eq(1)
      expect(row.video_index).to eq(0)
    end

    it "falls back to white when the user has no colour permission" do
      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "colored",
             at_ms: 0,
             style: "scroll",
             color: "#ff0000",
           }

      expect(VideoRoom::Danmaku.last.color).to eq("#ffffff")
    end

    it "keeps the colour for a staff member" do
      admin = Fabricate(:admin)
      sign_in(admin)
      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "staff",
             at_ms: 0,
             style: "scroll",
             color: "#ff5722",
           }

      expect(VideoRoom::Danmaku.last.color).to eq("#ff5722")
    end

    it "enforces the rate limit" do
      # 测试环境默认把限流关了（spec/support/test_setup.rb），这条要自己打开。
      RateLimiter.enable
      RateLimiter.clear_all_global!
      sign_in(user)
      SiteSetting.video_room_danmaku_rate_limit = 2

      2.times do |i|
        post "/video-room/danmaku/#{topic.id}/0.json",
             params: {
               body: "n#{i}",
               at_ms: i,
               style: "scroll",
             }
        expect(response.status).to eq(201)
      end

      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "over",
             at_ms: 9,
             style: "scroll",
           }
      expect(response.status).to eq(429)
    ensure
      RateLimiter.disable
    end
  end

  describe "#destroy" do
    fab!(:danmaku) do
      VideoRoom::Danmaku.create!(
        topic_id: topic.id,
        video_index: 0,
        user_id: user.id,
        body: "mine",
        at_ms: 0,
        style: 0,
        color: "#ffffff",
      )
    end

    it "lets the author delete inside the undo window" do
      sign_in(user)
      delete "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}.json"
      expect(response.status).to eq(200)
      expect(danmaku.reload.deleted_at).to be_present
    end

    it "refuses the author after the undo window" do
      sign_in(user)
      danmaku.update_columns(created_at: 10.minutes.ago)
      delete "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}.json"
      expect(response.status).to eq(403)
    end

    it "lets staff delete at any time" do
      admin = Fabricate(:admin)
      sign_in(admin)
      danmaku.update_columns(created_at: 10.minutes.ago)
      delete "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}.json"
      expect(response.status).to eq(200)
    end
  end

  describe "#flag" do
    fab!(:danmaku) do
      VideoRoom::Danmaku.create!(
        topic_id: topic.id,
        video_index: 0,
        user_id: user.id,
        body: "flagged",
        at_ms: 0,
        style: 0,
        color: "#ffffff",
      )
    end

    it "refuses flagging your own danmaku" do
      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}/flag.json", params: { reason: "x" }
      expect(response.status).to eq(422)
    end

    it "creates a reviewable for another user" do
      other = Fabricate(:user)
      sign_in(other)
      expect {
        post "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}/flag.json", params: { reason: "spam" }
      }.to change { ReviewableVideoRoomDanmaku.count }.by(1)
      expect(response.status).to eq(200)
    end
  end
end
