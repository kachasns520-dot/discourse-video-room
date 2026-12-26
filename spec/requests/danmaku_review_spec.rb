# frozen_string_literal: true

# 审核链路：命中「需要审核」词的弹幕要进官方 /review 队列，
# 员工同意之后出现在公开列表里，同意删除之后消失。
RSpec.describe "VideoRoom 弹幕审核队列" do
  fab!(:user) { Fabricate(:user, trust_level: TrustLevel[1]) }
  fab!(:reporter) { Fabricate(:user, trust_level: TrustLevel[1]) }
  fab!(:admin)
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, category: category) }

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    SiteSetting.video_room_danmaku_categories = ""
    SiteSetting.video_room_danmaku_min_trust_level = 1
  end

  def submit(body)
    sign_in(user)
    post "/video-room/danmaku/#{topic.id}/0.json",
         params: {
           body: body,
           at_ms: 0,
           style: "scroll",
           color: "#ffffff",
         }
  end

  def published_ids
    get "/video-room/danmaku/#{topic.id}/0.json"
    response.parsed_body["danmaku"].map { it["id"] }
  end

  describe "命中需要审核的词" do
    before do
      Fabricate(:watched_word, word: "reviewme", action: WatchedWord.actions[:require_approval])
    end

    it "进官方审核队列，且不进公开列表" do
      expect { submit("please reviewme") }.to change {
        ReviewableVideoRoomDanmaku.pending.count
      }.by(1)

      danmaku = VideoRoom::Danmaku.last
      expect(danmaku.pending_review).to eq(true)
      expect(published_ids).not_to include(danmaku.id)

      reviewable = ReviewableVideoRoomDanmaku.last
      expect(reviewable.target).to eq(danmaku)
      expect(reviewable.topic).to eq(topic)
    end

    it "员工同意之后出现在列表里" do
      submit("please reviewme")
      danmaku = VideoRoom::Danmaku.last
      reviewable = ReviewableVideoRoomDanmaku.last

      reviewable.perform_agree_and_publish(admin, {})

      expect(danmaku.reload.pending_review).to eq(false)
      expect(published_ids).to include(danmaku.id)
    end

    it "同意删除之后还是不在列表里" do
      submit("please reviewme")
      danmaku = VideoRoom::Danmaku.last
      reviewable = ReviewableVideoRoomDanmaku.last

      reviewable.perform_agree_and_delete(admin, {})

      expect(danmaku.reload.deleted_at).to be_present
      expect(published_ids).not_to include(danmaku.id)
    end
  end

  describe "普通弹幕的举报" do
    it "举报进审核队列，同意后弹幕被软删" do
      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/0.json",
           params: {
             body: "normal one",
             at_ms: 0,
             style: "scroll",
             color: "#ffffff",
           }
      danmaku = VideoRoom::Danmaku.last

      # 举报和发必须是两个人，否则会被「不能举报自己」挡下
      sign_in(reporter)
      post "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}/flag.json", params: { reason: "spam" }
      expect(response.status).to eq(200), "flag 返回 #{response.status}: #{response.body[0, 300]}"
      expect(ReviewableVideoRoomDanmaku.pending.count).to eq(1)

      reviewable = ReviewableVideoRoomDanmaku.last
      reviewable.perform_agree_and_delete(admin, {})

      expect(danmaku.reload.deleted_at).to be_present
      expect(published_ids).not_to include(danmaku.id)
    end
  end
end
