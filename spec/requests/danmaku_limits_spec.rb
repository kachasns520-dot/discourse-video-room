# frozen_string_literal: true

# 这四条都是「调用方传了界面上传不出来的参数」才会撞到的问题，
# 但撞到的时候表现很难看（500、孤儿行、永久堆积的脏数据），所以锁住。
RSpec.describe "VideoRoom 输入边界与清理" do
  fab!(:user) { Fabricate(:user, trust_level: TrustLevel[1]) }
  fab!(:admin)
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, category: category) }

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    SiteSetting.video_room_danmaku_categories = ""
    SiteSetting.video_room_danmaku_min_trust_level = 1
  end

  def make_danmaku(topic:, author:, body: "hello", at_ms: 1_000, video_index: 0)
    VideoRoom::Danmaku.create!(
      topic_id: topic.id,
      video_index: video_index,
      user_id: author.id,
      body: body,
      at_ms: at_ms,
      style: 0,
      color: "#ffffff",
    )
  end

  describe "video_index 校验" do
    it "负数发不出去，返回 422 而不是 500" do
      sign_in(user)
      post "/video-room/danmaku/#{topic.id}/-5.json",
           params: {
             body: "hi",
             at_ms: 0,
             style: "scroll",
             color: "#ffffff",
           }
      expect(response.status).to eq(422)
      expect(VideoRoom::Danmaku.where(topic_id: topic.id).count).to eq(0)
    end

    it "举报时负集数也是 422" do
      danmaku = make_danmaku(topic: topic, author: user)

      sign_in(admin)
      post "/video-room/danmaku/#{topic.id}/-1/#{danmaku.id}/flag.json", params: { reason: "spam" }
      expect(response.status).to eq(422)
    end

    it "删除时负集数也是 422" do
      danmaku = make_danmaku(topic: topic, author: user)

      sign_in(admin)
      delete "/video-room/danmaku/#{topic.id}/-1/#{danmaku.id}.json"
      expect(response.status).to eq(422)
      expect(danmaku.reload.deleted_at).to be_nil
    end
  end

  describe "分页游标" do
    it "limit=1 且有 2 条时不报错，还带回游标" do
      2.times { |i| make_danmaku(topic: topic, author: user, body: "row#{i}", at_ms: i * 1_000) }

      get "/video-room/danmaku/#{topic.id}/0.json", params: { limit: 1 }

      expect(response.status).to eq(200)
      body = response.parsed_body
      expect(body["danmaku"].length).to eq(1)
      expect(body["next_cursor"]).to be_present
      expect(body["next_cursor"]["id"]).to eq(body["danmaku"].first["id"])
    end

    it "刚好一页时不带游标" do
      make_danmaku(topic: topic, author: user, body: "only one")

      get "/video-room/danmaku/#{topic.id}/0.json", params: { limit: 1 }

      expect(response.status).to eq(200)
      expect(response.parsed_body["next_cursor"]).to be_nil
    end
  end

  describe "删帖清理" do
    it "帖子被删掉时把它的弹幕一起清掉" do
      doomed_post = Fabricate(:post)
      doomed = doomed_post.topic
      mine = make_danmaku(topic: doomed, author: user)
      other = make_danmaku(topic: topic, author: user, body: "other")

      PostDestroyer.new(admin, doomed_post).destroy

      expect(VideoRoom::Danmaku.where(id: mine.id)).to be_empty
      expect(VideoRoom::Danmaku.where(id: other.id)).to be_present
    end
  end
end
