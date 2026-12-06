# frozen_string_literal: true

# 这两条都是「在 dev 上真能炸」的问题，不是理论风险：
#   · 匿名化：以前的 handler 在 UserAnonymizer 的事务里抛异常，整笔匿名化回滚
#   · 广播范围：以前写死 group_ids: [everyone]，与核心的可见性规则不一致
RSpec.describe "VideoRoom 用户生命周期与广播范围" do
  fab!(:user) { Fabricate(:user, trust_level: TrustLevel[1]) }
  fab!(:admin)
  fab!(:public_category, :category)
  fab!(:public_topic) { Fabricate(:topic, category: public_category) }
  fab!(:private_group, :group)
  fab!(:private_category) { Fabricate(:private_category, group: private_group) }
  fab!(:private_topic) { Fabricate(:topic, category: private_category) }

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    SiteSetting.video_room_danmaku_categories = ""
    SiteSetting.video_room_danmaku_min_trust_level = 1
  end

  def make_danmaku(topic:, author:, body: "hello")
    VideoRoom::Danmaku.create!(
      topic_id: topic.id,
      video_index: 0,
      user_id: author.id,
      body: body,
      at_ms: 1_000,
      style: 0,
      color: "#ffffff",
    )
  end

  describe "匿名化" do
    it "不会因为弹幕表把整笔匿名化弄挂" do
      danmaku = make_danmaku(topic: public_topic, author: user)

      expect { UserAnonymizer.new(user, admin).make_anonymous }.not_to raise_error

      # 内容保留、作者换成匿名账号，和帖子 / chat 消息的行为一致
      danmaku.reload
      expect(danmaku.user_id).to be_present
      expect(User.find_by(id: danmaku.user_id)&.username).to start_with("anon")
    end
  end

  describe "彻底删除用户" do
    it "把他的弹幕软删" do
      danmaku = make_danmaku(topic: public_topic, author: user)

      UserDestroyer.new(admin).destroy(user, { delete_posts: true })

      expect(danmaku.reload.deleted_at).to be_present
    end
  end

  describe "广播范围" do
    it "公开话题不带任何限制参数" do
      expect(VideoRoom::CreateDanmaku.audience_for(public_topic)).to eq({})
    end

    it "读受限分类只推给那几条 group_id" do
      audience = VideoRoom::CreateDanmaku.audience_for(private_topic)

      expect(audience[:group_ids]).to contain_exactly(private_group.id)
    end

    it "读受限但名单为空时不推，而不是变成不限制" do
      private_topic.category.category_groups.delete_all
      private_topic.category.update_columns(read_restricted: true)
      private_topic.reload

      expect(VideoRoom::CreateDanmaku.audience_for(private_topic)).to be_nil
    end

    it "发到读受限分类时，广播带上那个组而不是 everyone" do
      private_group.add(user)

      messages =
        MessageBus.track_publish("/video-room/danmaku/#{private_topic.id}/0") do
          sign_in(user)
          post "/video-room/danmaku/#{private_topic.id}/0.json",
               params: {
                 body: "secret",
                 at_ms: 0,
                 style: "scroll",
                 color: "#ffffff",
               }
          expect(response.status).to eq(201)
        end

      expect(messages.size).to eq(1)
      expect(messages.first.group_ids).to contain_exactly(private_group.id)
      expect(messages.first.group_ids).not_to include(Group::AUTO_GROUPS[:everyone])
    end
  end
end
