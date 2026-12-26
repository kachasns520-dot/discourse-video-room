# frozen_string_literal: true

require "rails_helper"

RSpec.describe "VideoRoom continuous danmaku sync" do
  fab!(:admin, :admin)
  fab!(:topic)
  let!(:episode) do
    VideoRoom::Episode.create!(
      topic_id: topic.id,
      position: 0,
      kind: "youtube",
      video_id: "dQw4w9WgXcQ",
    )
  end

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    sign_in(admin)
  end

  it "enables sync on a YouTube target with an independent Bilibili source" do
    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1aUsH6jEAV",
           page: 2,
           offset_ms: 1500,
         }

    expect(response.status).to eq(200)
    payload = response.parsed_body["subscription"]
    expect(payload).to include(
      "bvid" => "BV1aUsH6jEAV",
      "page" => 2,
      "offset_ms" => 1500,
      "video_index" => 0,
      "enabled" => true,
    )

    get "/video-room/danmaku_sync/#{topic.id}/0.json"
    expect(response.parsed_body.dig("subscription", "bvid")).to eq("BV1aUsH6jEAV")
  end

  it "uses the existing subscription's BV when the switch sends no BV" do
    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1aUsH6jEAV",
           page: 1,
         }
    expect(response.status).to eq(200)

    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json", params: { page: 3, offset_ms: 500 }
    expect(response.status).to eq(200)
    expect(response.parsed_body.dig("subscription", "bvid")).to eq("BV1aUsH6jEAV")
    expect(response.parsed_body.dig("subscription", "page")).to eq(3)
  end

  it "switches BV on the same target without creating a second subscription" do
    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1aUsH6jEAV",
           page: 1,
         }
    expect(response.status).to eq(200)

    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1xx411c7mD",
           page: 1,
         }
    expect(response.status).to eq(200)
    expect(VideoRoom::DanmakuSyncSubscription.where(topic_id: topic.id).count).to eq(1)
    expect(
      VideoRoom::DanmakuSyncSubscription.find_by(topic_id: topic.id, video_index: 0).bvid,
    ).to eq("BV1xx411c7mD")
  end

  it "requires a BV when a non-Bilibili target has no saved subscription" do
    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json", params: { page: 1 }

    expect(response.status).to eq(422)
    expect(response.parsed_body["error"]).to eq(I18n.t("video_room.import.missing_bv"))
    expect(VideoRoom::DanmakuSyncSubscription.where(topic_id: topic.id).count).to eq(0)
  end

  it "works when the target is a local m3u8 episode" do
    episode.update!(kind: "file", video_id: "/kpv-test/master.m3u8")

    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1aUsH6jEAV",
           page: 1,
         }

    expect(response.status).to eq(200)
    expect(response.parsed_body.dig("subscription", "bvid")).to eq("BV1aUsH6jEAV")
  end

  it "queues a manual sync for the target" do
    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1aUsH6jEAV",
           page: 1,
         }
    expect(response.status).to eq(200)

    post "/video-room/danmaku_sync/#{topic.id}/0/run.json"
    expect(response.status).to eq(202)
    expect(response.parsed_body["queued"]).to eq(true)
  end

  it "returns imported Bilibili rows from a YouTube target through the danmaku API" do
    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1aUsH6jEAV",
           page: 1,
         }
    expect(response.status).to eq(200)

    allow(VideoRoom::BilibiliDanmaku).to receive(:fetch).and_return(
      entries: [
        { at_ms: 1000, style: 0, color: "#ffffff", body: "hello", dmid: "123", user_hash: "hash" },
      ],
      cid: 1,
      part: "P1",
      duration: 60,
    )

    Jobs::VideoRoomSyncDanmaku.new.execute(
      "subscription_id" =>
        VideoRoom::DanmakuSyncSubscription.find_by(topic_id: topic.id, video_index: 0).id,
    )

    get "/video-room/danmaku/#{topic.id}/0.json"
    expect(response.status).to eq(200)
    expect(response.parsed_body["danmaku"].map { |item| item["body"] }).to include("hello")
  end

  it "works when the target is a local mp4 episode" do
    episode.update!(kind: "file", video_id: "/uploads/test.mp4")

    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1aUsH6jEAV",
           page: 1,
         }

    expect(response.status).to eq(200)
    expect(response.parsed_body.dig("subscription", "bvid")).to eq("BV1aUsH6jEAV")
  end

  it "moves a source subscription instead of colliding with the old source identity" do
    second =
      VideoRoom::Episode.create!(
        topic_id: topic.id,
        position: 1,
        kind: "youtube",
        video_id: "abc123",
      )
    VideoRoom::DanmakuSyncSubscription.create!(
      topic_id: topic.id,
      episode_id: second.id,
      video_index: 1,
      bvid: "BV1xx411c7mD",
      page: 1,
      offset_ms: 0,
      enabled: false,
      created_by_id: admin.id,
    )

    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1xx411c7mD",
           page: 1,
         }

    expect(response.status).to eq(200)
    expect(VideoRoom::DanmakuSyncSubscription.where(topic_id: topic.id).count).to eq(1)
    expect(
      VideoRoom::DanmakuSyncSubscription.find_by(topic_id: topic.id, video_index: 0).bvid,
    ).to eq("BV1xx411c7mD")
  end

  it "hides rows from the previous BV after switching the subscription source" do
    VideoRoom::Danmaku.create!(
      topic_id: topic.id,
      video_index: 0,
      user_id: admin.id,
      body: "old source",
      at_ms: 1000,
      style: 0,
      color: "#ffffff",
      source_kind: "bilibili",
      source_video_id: "BV1aUsH6jEAV",
      source_uid: "bilibili:old",
    )
    VideoRoom::Danmaku.create!(
      topic_id: topic.id,
      video_index: 0,
      user_id: admin.id,
      body: "new source",
      at_ms: 2000,
      style: 0,
      color: "#ffffff",
      source_kind: "bilibili",
      source_video_id: "BV1xx411c7mD",
      source_uid: "bilibili:new",
    )

    post "/video-room/danmaku_sync/#{topic.id}/0/enable.json",
         params: {
           bvid: "BV1xx411c7mD",
           page: 1,
         }
    expect(response.status).to eq(200)

    get "/video-room/danmaku/#{topic.id}/0.json"
    bodies = response.parsed_body["danmaku"].map { |item| item["body"] }
    expect(bodies).to include("new source")
    expect(bodies).not_to include("old source")
  end
end
