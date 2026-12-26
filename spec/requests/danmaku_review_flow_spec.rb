# frozen_string_literal: true

# 举报 + 审核两条链路的端到端断言。
RSpec.describe "VideoRoom 举报与审核链路" do
  fab!(:author) { Fabricate(:user, trust_level: TrustLevel[1]) }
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

  def post_danmaku(body)
    sign_in(author)
    post "/video-room/danmaku/#{topic.id}/0.json",
         params: {
           body: body,
           at_ms: 0,
           style: "scroll",
           color: "#ffffff",
         }
    VideoRoom::Danmaku.last
  end

  it "举报后出现在 /review，并且审阅里能拿到四个动作" do
    danmaku = post_danmaku("举报目标")
    sign_in(reporter)
    post "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}/flag.json", params: { reason: "spam" }
    expect(response.status).to eq(200)

    reviewable = ReviewableVideoRoomDanmaku.last
    expect(reviewable.target).to eq(danmaku)

    actions = reviewable.actions_for(admin.guardian, {}).to_a.map { |a| a.id.split("-").last }
    expect(actions).to include("agree_and_delete")
    expect(actions).to include("disagree")
  end

  it "举报被同意后弹幕不再出现在公开列表" do
    danmaku = post_danmaku("会被删掉的")
    sign_in(reporter)
    post "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}/flag.json", params: { reason: "spam" }

    ReviewableVideoRoomDanmaku.last.perform_agree_and_delete(admin, {})

    expect(danmaku.reload.deleted_at).to be_present
    get "/video-room/danmaku/#{topic.id}/0.json"
    expect(response.parsed_body["danmaku"].map { |r| r["id"] }).not_to include(danmaku.id)
  end

  it "命中审核词的弹幕进队列、同意后公开" do
    Fabricate(:watched_word, word: "reviewme", action: WatchedWord.actions[:require_approval])

    sign_in(author)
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
    expect(ReviewableVideoRoomDanmaku.pending.count).to eq(1)

    get "/video-room/danmaku/#{topic.id}/0.json"
    expect(response.parsed_body["danmaku"].map { |r| r["id"] }).not_to include(danmaku.id)

    ReviewableVideoRoomDanmaku.last.perform_agree_and_publish(admin, {})

    expect(danmaku.reload.pending_review).to eq(false)
    get "/video-room/danmaku/#{topic.id}/0.json"
    expect(response.parsed_body["danmaku"].map { |r| r["id"] }).to include(danmaku.id)
  end

  it "待审的弹幕也能直接在审核里删掉" do
    Fabricate(:watched_word, word: "reviewme", action: WatchedWord.actions[:require_approval])
    sign_in(author)
    post "/video-room/danmaku/#{topic.id}/0.json",
         params: {
           body: "请 reviewme",
           at_ms: 0,
           style: "scroll",
           color: "#ffffff",
         }
    danmaku = VideoRoom::Danmaku.last

    ReviewableVideoRoomDanmaku.last.perform_agree_and_delete(admin, {})

    danmaku.reload
    expect(danmaku.deleted_at).to be_present
    expect(danmaku.pending_review).to eq(false)
  end
end
