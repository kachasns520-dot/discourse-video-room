# frozen_string_literal: true

# 这一批覆盖的是「安全检查」而不是功能：
#   · 举报 / 删除只能作用在弹幕自己的话题上（越权）
#   · 屏蔽词拦得住、替换词改得掉
#   · 举报有信任等级与频率门槛
RSpec.describe "VideoRoom 弹幕安全检查" do
  fab!(:user) { Fabricate(:user, trust_level: TrustLevel[1]) }
  fab!(:other) { Fabricate(:user, trust_level: TrustLevel[1]) }
  fab!(:staff, :admin)
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, category: category) }
  fab!(:other_topic) { Fabricate(:topic, category: category) }

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    SiteSetting.video_room_danmaku_categories = ""
    SiteSetting.video_room_danmaku_min_trust_level = 1
    SiteSetting.video_room_danmaku_flag_min_trust_level = 1
  end

  def make_danmaku(topic:, user:, body: "hello")
    VideoRoom::Danmaku.create!(
      topic_id: topic.id,
      video_index: 0,
      user_id: user.id,
      body: body,
      at_ms: 1000,
      style: 0,
      color: "#ffffff",
    )
  end

  describe "越权" do
    it "不能举报别的话题下的弹幕" do
      danmaku = make_danmaku(topic: other_topic, user: other)

      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}/flag.json", params: { reason: "spam" }
      expect(response.status).to eq(404)
    end

    it "不能删别的话题下的弹幕" do
      danmaku = make_danmaku(topic: other_topic, user: other)

      sign_in(user)
      delete "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}.json"
      expect(response.status).to eq(404)
      expect(danmaku.reload.deleted_at).to be_nil
    end

    it "不能举报别的集数下的弹幕" do
      danmaku = make_danmaku(topic: topic, user: other)

      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/3/#{danmaku.id}/flag.json", params: { reason: "spam" }
      expect(response.status).to eq(404)
    end
  end

  describe "举报门槛" do
    it "信任等级不够时拒绝" do
      SiteSetting.video_room_danmaku_flag_min_trust_level = 2
      danmaku = make_danmaku(topic: topic, user: other)

      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}/flag.json", params: { reason: "spam" }
      expect(response.status).to eq(403)
    end

    it "员工不受信任等级限制" do
      SiteSetting.video_room_danmaku_flag_min_trust_level = 4
      danmaku = make_danmaku(topic: topic, user: other)

      sign_in(staff)
      post "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}/flag.json", params: { reason: "spam" }
      expect(response.status).to eq(200)
    end

    it "举报原因只接受预设值，其余输入落到默认值" do
      danmaku = make_danmaku(topic: topic, user: other)

      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}/flag.json",
           params: {
             reason: "<script>alert(1)</script>",
           }

      expect(response.status).to eq(200)
      expect(ReviewableVideoRoomDanmaku.last.payload["reason"]).to eq("inappropriate")
    end
  end

  describe "内容审核" do
    it "命中屏蔽词的弹幕发不出去" do
      Fabricate(:watched_word, word: "badword", action: WatchedWord.actions[:block])

      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "this has badword inside",
             at_ms: 0,
             style: "scroll",
             color: "#ffffff",
           }

      expect(response.status).to eq(422)
      expect(VideoRoom::Danmaku.where("body LIKE ?", "%badword%")).to be_empty
    end

    it "命中替换词的弹幕落库前就被换掉" do
      Fabricate(
        :watched_word,
        word: "damn",
        action: WatchedWord.actions[:censor],
        replacement: "***",
      )

      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "what a damn thing",
             at_ms: 0,
             style: "scroll",
             color: "#ffffff",
           }

      expect(response.status).to eq(201)
      # 替换成什么由核心决定（现在是 ■），这里只要求原文不再出现
      expect(VideoRoom::Danmaku.last.body).not_to include("damn")
    end

    it "命中需要审核词时存成待审、不进公开列表" do
      Fabricate(:watched_word, word: "reviewme", action: WatchedWord.actions[:require_approval])

      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "please reviewme",
             at_ms: 0,
             style: "scroll",
             color: "#ffffff",
           }

      expect(response.status).to eq(201)
      danmaku = VideoRoom::Danmaku.last
      expect(danmaku.pending_review).to eq(true)

      get "/video-room/danmaku/#{topic.id}/0.json"
      expect(response.status).to eq(200)
      expect(response.parsed_body["danmaku"].map { it["id"] }).not_to include(danmaku.id)
    end
  end

  describe "分段读取" do
    it "按 from_ms / to_ms 只回那一段" do
      early = make_danmaku(topic: topic, user: other, body: "early")
      early.update!(at_ms: 1_000)
      late = make_danmaku(topic: topic, user: other, body: "late")
      late.update!(at_ms: 60_000)

      get "/video-room/danmaku/#{topic.id}/0.json", params: { from_ms: 0, to_ms: 5_000 }
      expect(response.status).to eq(200)
      ids = response.parsed_body["danmaku"].map { it["id"] }
      expect(ids).to include(early.id)
      expect(ids).not_to include(late.id)
    end
  end
end
