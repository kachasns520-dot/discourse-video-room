# frozen_string_literal: true

require "rails_helper"

RSpec.describe "VideoRoom review queue" do
  fab!(:admin)
  fab!(:author) { Fabricate(:user, trust_level: TrustLevel[1]) }
  fab!(:reporter) { Fabricate(:user, trust_level: TrustLevel[1]) }
  fab!(:topic)
  fab!(:danmaku) do
    VideoRoom::Danmaku.create!(
      topic_id: topic.id,
      video_index: 0,
      user_id: author.id,
      body: "举报目标",
      at_ms: 100,
      style: 0,
      color: "#ffffff",
    )
  end

  let!(:reviewable) do
    ReviewableVideoRoomDanmaku.needs_review!(
      topic: topic,
      created_by: reporter,
      target: danmaku,
      target_created_by: author,
      reviewable_by_moderator: true,
      potential_spam: false,
      payload: {
        "danmaku_body" => danmaku.body,
        "reason" => "spam",
      },
    )
  end

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    reviewable
  end

  it "lists the danmaku reviewable with its payload and a safe target type" do
    sign_in(admin)

    get "/review.json"

    expect(response.status).to eq(200)
    item = response.parsed_body["reviewables"].find { |row| row["id"] == reviewable.id }
    expect(item).to be_present
    expect(item["type"]).to eq("ReviewableVideoRoomDanmaku")
    expect(item["target_type"]).to eq("Post")
    expect(item["payload"]).to include("danmaku_body" => "举报目标", "reason" => "spam")
    expect(item["topic_title"]).to eq(topic.title)
  end

  it "exposes localized zh_CN action titles" do
    sign_in(admin)
    I18n.with_locale(:zh_CN) do
      actions = reviewable.actions_for(admin.guardian, {}).to_a
      titles = actions.map { |action| I18n.t(action.label) }
      expect(titles).to include("同意并删除", "不同意")
    end
  end
end
