# frozen_string_literal: true

# MessageBus 推送：新人发一条，订阅那个频道的客户端应该收到。
RSpec.describe "VideoRoom 弹幕实时推送" do
  fab!(:user) { Fabricate(:user, trust_level: TrustLevel[1]) }
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, category: category) }
  fab!(:admin)

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    SiteSetting.video_room_danmaku_categories = ""
    SiteSetting.video_room_danmaku_min_trust_level = 1
  end

  it "发一条弹幕就推到那个频道" do
    messages =
      MessageBus.track_publish("/video-room/danmaku/#{topic.id}/0") do
        sign_in(user)
        post "/video-room/danmaku/#{topic.id}/0.json",
             params: {
               body: "hi there",
               at_ms: 0,
               style: "scroll",
               color: "#ffffff",
             }
        expect(response.status).to eq(201)
      end

    expect(messages.size).to eq(1)
    payload = messages.first.data
    expect(payload[:body]).to eq("hi there")
    expect(payload[:id]).to be_present
  end

  it "待审的弹幕不推" do
    Fabricate(:watched_word, word: "reviewme", action: WatchedWord.actions[:require_approval])

    messages =
      MessageBus.track_publish("/video-room/danmaku/#{topic.id}/0") do
        sign_in(user)
        post "/video-room/danmaku/#{topic.id}/0.json",
             params: {
               body: "please reviewme",
               at_ms: 0,
               style: "scroll",
               color: "#ffffff",
             }
        expect(response.status).to eq(201)
      end

    expect(messages).to be_empty
  end

  it "删除时不推（由调用方自己从列表里去掉）" do
    danmaku =
      VideoRoom::Danmaku.create!(
        topic_id: topic.id,
        video_index: 0,
        user_id: user.id,
        body: "x",
        at_ms: 0,
        style: 0,
        color: "#ffffff",
      )

    messages =
      MessageBus.track_publish("/video-room/danmaku/#{topic.id}/0") do
        sign_in(admin)
        delete "/video-room/danmaku/#{topic.id}/0/#{danmaku.id}.json"
        expect(response.status).to eq(200)
      end

    expect(messages).to be_empty
  end
end
