# frozen_string_literal: true

require "rails_helper"

RSpec.describe VideoRoom::DanmakuImporter do
  fab!(:topic)
  fab!(:user)

  def data_for(dmid:, body: "hello", at_ms: 1000)
    {
      entries: [
        { at_ms: at_ms, style: 0, color: "#ffffff", body: body, dmid: dmid, user_hash: "hash" },
      ],
      cid: 123,
      part: "P1",
      duration: 60,
    }
  end

  it "does not duplicate the same dmid on a second import" do
    first =
      described_class.call(
        topic:,
        video_index: 0,
        bvid: "BV1xx411c7mD",
        page: 1,
        offset_ms: 0,
        user:,
        data: data_for(dmid: "100"),
      )
    second =
      described_class.call(
        topic:,
        video_index: 0,
        bvid: "BV1xx411c7mD",
        page: 1,
        offset_ms: 0,
        user:,
        data: data_for(dmid: "100"),
      )

    expect(first.inserted).to eq(1)
    expect(second.inserted).to eq(0)
    expect(VideoRoom::Danmaku.where(topic_id: topic.id).count).to eq(1)
  end

  it "adopts a legacy row instead of creating a duplicate" do
    legacy =
      VideoRoom::Danmaku.create!(
        topic_id: topic.id,
        video_index: 0,
        user_id: user.id,
        body: "hello",
        at_ms: 1000,
        style: 0,
        color: "#ffffff",
        source_uid: "legacy:old",
      )

    result =
      described_class.call(
        topic:,
        video_index: 0,
        bvid: "BV1xx411c7mD",
        page: 1,
        offset_ms: 0,
        user:,
        data: data_for(dmid: "200"),
      )

    expect(result.inserted).to eq(0)
    expect(VideoRoom::Danmaku.where(topic_id: topic.id).count).to eq(1)
    expect(legacy.reload.source_uid).to eq("bilibili:200")
  end

  it "keeps rows from different Bilibili sources separate on the same target" do
    described_class.call(
      topic:,
      video_index: 0,
      bvid: "BV1aUsH6jEAV",
      page: 1,
      offset_ms: 0,
      user:,
      data: data_for(dmid: "same"),
    )
    described_class.call(
      topic:,
      video_index: 0,
      bvid: "BV1xx411c7mD",
      page: 1,
      offset_ms: 0,
      user:,
      data: data_for(dmid: "same"),
    )

    rows = VideoRoom::Danmaku.where(topic_id: topic.id, video_index: 0).order(:id)
    expect(rows.count).to eq(2)
    expect(rows.pluck(:source_video_id)).to contain_exactly("BV1aUsH6jEAV", "BV1xx411c7mD")
  end

  it "refreshes the body on re-import but keeps created_at and user_id" do
    described_class.call(
      topic:,
      video_index: 0,
      bvid: "BV1xx411c7mD",
      page: 1,
      offset_ms: 0,
      user:,
      data: data_for(dmid: "300"),
    )
    row = VideoRoom::Danmaku.find_by!(source_uid: "bilibili:300")
    row.update_columns(created_at: 3.days.ago, user_id: user.id + 1000, body: "old")

    result =
      described_class.call(
        topic:,
        video_index: 0,
        bvid: "BV1xx411c7mD",
        page: 1,
        offset_ms: 0,
        user:,
        data: data_for(dmid: "300", body: "new body"),
      )

    expect(result.inserted).to eq(0)
    expect(row.reload.body).to eq("new body")
    expect(row.user_id).to eq(user.id + 1000)
    expect(row.created_at.to_i).to eq(3.days.ago.to_i)
  end

  it "stops adding new rows once the per-video cap is reached" do
    SiteSetting.video_room_danmaku_max_per_video = 1
    data = {
      entries: [
        { at_ms: 1000, style: 0, color: "#ffffff", body: "a", dmid: "1", user_hash: "h" },
        { at_ms: 2000, style: 0, color: "#ffffff", body: "b", dmid: "2", user_hash: "h" },
      ],
      cid: 1,
      part: "P1",
      duration: 60,
    }

    result =
      described_class.call(
        topic:,
        video_index: 0,
        bvid: "BV1xx411c7mD",
        page: 1,
        offset_ms: 0,
        user:,
        data:,
      )

    expect(result.inserted).to eq(1)
    expect(result.fetched).to eq(2)
    expect(VideoRoom::Danmaku.where(topic_id: topic.id).count).to eq(1)
  end
end
