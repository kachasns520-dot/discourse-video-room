# frozen_string_literal: true

require "rails_helper"

RSpec.describe Jobs::VideoRoomSyncDanmaku do
  fab!(:topic)
  fab!(:staff, :admin)

  let!(:episode) do
    VideoRoom::Episode.create!(
      topic_id: topic.id,
      position: 0,
      kind: "youtube",
      video_id: "dQw4w9WgXcQ",
    )
  end

  let!(:subscription) do
    VideoRoom::DanmakuSyncSubscription.create!(
      topic_id: topic.id,
      episode_id: episode.id,
      video_index: 0,
      bvid: "BV1aUsH6jEAV",
      page: 1,
      offset_ms: 0,
      enabled: true,
      next_sync_at: Time.zone.now,
      created_by_id: staff.id,
    )
  end

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
  end

  def payload(dmid, at_ms: 1000)
    {
      entries: [{ at_ms:, style: 0, color: "#ffffff", body: "hello", dmid:, user_hash: "hash" }],
      cid: 1,
      part: "P1",
      duration: 60,
    }
  end

  it "writes imported rows into a YouTube target" do
    allow(VideoRoom::BilibiliDanmaku).to receive(:fetch).and_return(payload("123"))

    described_class.new.execute("subscription_id" => subscription.id)

    row = VideoRoom::Danmaku.find_by!(topic_id: topic.id, video_index: 0)
    expect(row.body).to eq("hello")
    expect(row.source_video_id).to eq("BV1aUsH6jEAV")
  end

  it "applies the subscription offset when writing into a local m3u8 target" do
    episode.update!(kind: "file", video_id: "/kpv-test/master.m3u8")
    subscription.update_columns(offset_ms: 2000)
    allow(VideoRoom::BilibiliDanmaku).to receive(:fetch).and_return(payload("456", at_ms: 1000))

    described_class.new.execute("subscription_id" => subscription.id)

    row = VideoRoom::Danmaku.find_by!(topic_id: topic.id, video_index: 0)
    expect(row.at_ms).to eq(3000)
    expect(subscription.reload.last_new_count).to eq(1)
  end

  it "writes rows idempotently and records successful runs" do
    allow(VideoRoom::BilibiliDanmaku).to receive(:fetch).and_return(payload("123"))

    described_class.new.execute("subscription_id" => subscription.id)
    described_class.new.execute("subscription_id" => subscription.id)

    expect(VideoRoom::Danmaku.where(topic_id: topic.id).count).to eq(1)
    expect(
      VideoRoom::DanmakuSyncRun.where(subscription_id: subscription.id, status: "done").count,
    ).to eq(2)
  end

  it "disables the subscription on a 404" do
    allow(VideoRoom::BilibiliDanmaku).to receive(:fetch).and_raise(
      VideoRoom::BilibiliDanmaku::FetchError.new("404", http_status: 404),
    )

    described_class.new.execute("subscription_id" => subscription.id)

    expect(subscription.reload.enabled).to eq(false)
    expect(subscription.disabled_reason).to eq("video_not_found")
  end
end
