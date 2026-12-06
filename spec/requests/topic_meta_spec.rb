# frozen_string_literal: true

RSpec.describe VideoRoom::TopicMetaController do
  fab!(:user)
  fab!(:topic)
  fab!(:first_post) { Fabricate(:post, topic: topic, post_number: 1) }

  before do
    SiteSetting.video_room_enabled = true
    sign_in(user)
  end

  describe "POST /video-room/topic/:topic_id/duration" do
    it "登录用户可以提交时长" do
      post "/video-room/topic/#{topic.id}/duration.json", params: { duration_seconds: 331 }

      expect(response.status).to eq(200)
      expect(VideoRoom::TopicMeta.find_by(topic_id: topic.id).duration_ms).to eq(331_000)
    end

    it "无权看这帖的用户被拒" do
      # 私有分类里的帖子，普通用户看不到，也就不该能给它回传时长
      private_category = Fabricate(:private_category, group: Fabricate(:group))
      private_topic = Fabricate(:topic, category: private_category)

      post "/video-room/topic/#{private_topic.id}/duration.json",
           params: {
             duration_seconds: 331,
           }

      expect(response.status).to eq(404)
    end

    it "非法时长被拒" do
      post "/video-room/topic/#{topic.id}/duration.json", params: { duration_seconds: 0 }
      expect(response.status).to eq(400)

      post "/video-room/topic/#{topic.id}/duration.json", params: { duration_seconds: -5 }
      expect(response.status).to eq(400)

      post "/video-room/topic/#{topic.id}/duration.json", params: { duration_seconds: 999_999 }
      expect(response.status).to eq(400)
    end

    it "不存在的帖子返回 404" do
      post "/video-room/topic/999999/duration.json", params: { duration_seconds: 10 }

      expect(response.status).to eq(404)
    end

    it "只写时长，不动封面" do
      VideoRoom::TopicMeta.create!(
        topic_id: topic.id,
        cover_url: "/uploads/a.jpg",
        source_kind: "file",
      )

      post "/video-room/topic/#{topic.id}/duration.json", params: { duration_seconds: 120 }

      meta = VideoRoom::TopicMeta.find_by(topic_id: topic.id)
      expect(meta.cover_url).to eq("/uploads/a.jpg")
      expect(meta.duration_ms).to eq(120_000)
    end
  end
end
