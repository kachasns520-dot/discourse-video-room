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
    first = described_class.call(topic:, video_index: 0, bvid: "BV1xx411c7mD", page: 1, offset_ms: 0, user:, data: data_for(dmid: "100"))
    second = described_class.call(topic:, video_index: 0, bvid: "BV1xx411c7mD", page: 1, offset_ms: 0, user:, data: data_for(dmid: "100"))

    expect(first.inserted).to eq(1)
    expect(second.inserted).to eq(0)
    expect(VideoRoom::Danmaku.where(topic_id: topic.id).count).to eq(1)
  end

  it "adopts a legacy row instead of creating a duplicate" do
    legacy = VideoRoom::Danmaku.create!(
      topic_id: topic.id, video_index: 0, user_id: user.id, body: "hello", at_ms: 1000,
      style: 0, color: "#ffffff", source_uid: "legacy:old"
    )

    result = described_class.call(topic:, video_index: 0, bvid: "BV1xx411c7mD", page: 1, offset_ms: 0, user:, data: data_for(dmid: "200"))

    expect(result.inserted).to eq(0)
    expect(VideoRoom::Danmaku.where(topic_id: topic.id).count).to eq(1)
    expect(legacy.reload.source_uid).to eq("bilibili:200")
  end

  it "keeps rows from different Bilibili sources separate on the same target" do
    described_class.call(topic:, video_index: 0, bvid: "BV1aUsH6jEAV", page: 1, offset_ms: 0, user:, data: data_for(dmid: "same"))
    described_class.call(topic:, video_index: 0, bvid: "BV1xx411c7mD", page: 1, offset_ms: 0, user:, data: data_for(dmid: "same"))

    rows = VideoRoom::Danmaku.where(topic_id: topic.id, video_index: 0).order(:id)
    expect(rows.count).to eq(2)
    expect(rows.pluck(:source_video_id)).to contain_exactly("BV1aUsH6jEAV", "BV1xx411c7mD")
  end

end
