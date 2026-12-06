# frozen_string_literal: true

require "rails_helper"

RSpec.describe VideoRoom::DanmakuController do
  fab!(:user)
  fab!(:topic)

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
  end

  def row(at_ms, **attrs)
    VideoRoom::Danmaku.create!(
      { topic: topic, user: user, body: "test", at_ms: at_ms }.merge(attrs),
    )
  end

  def endpoint
    "/video-room/danmaku/#{topic.id}/0.json"
  end

  it "returns sparse minute counts without materializing rows" do
    row(0)
    row(59_999)
    row(60_000)
    row(180_000)
    row(20, deleted_at: Time.zone.now)
    row(20, pending_review: true)
    row(20, video_index: 1)
    get endpoint, params: { metadata_only: true }
    expect(response.status).to eq(200)
    expect(response.parsed_body["danmaku"]).to eq([])
    expect(response.parsed_body["buckets"]).to eq(
      [
        { "minute" => 0, "count" => 2 },
        { "minute" => 1, "count" => 1 },
        { "minute" => 3, "count" => 1 },
      ],
    )
  end

  it "returns empty buckets for an empty clip" do
    get endpoint, params: { metadata_only: true }
    expect(response.parsed_body["buckets"]).to eq([])
  end

  it "uses id as a tie breaker and continues from a cursor" do
    a = row(20)
    b = row(20)
    c = row(20)
    get endpoint, params: { from_ms: 0, to_ms: 60_000, limit: 2 }
    data = response.parsed_body
    expect(data["danmaku"].map { |r| r["id"] }).to eq([a.id, b.id])
    expect(data["next_cursor"]).to eq("at_ms" => 20, "id" => b.id)
    get endpoint,
        params: {
          snapshot_id: data["snapshot_id"],
          after_ms: 20,
          after_id: b.id,
          limit: 2,
        }
    expect(response.parsed_body["danmaku"].map { |r| r["id"] }).to eq([c.id])
    expect(response.parsed_body["next_cursor"]).to be_nil
  end

  it "keeps new arrivals out of lazy-loaded snapshot ranges" do
    a = row(60_000)
    get endpoint, params: { metadata_only: true }
    id = response.parsed_body["snapshot_id"]
    row(60_001)
    get endpoint, params: { snapshot_id: id, from_ms: 60_000, to_ms: 120_000 }
    expect(response.parsed_body["danmaku"].map { |r| r["id"] }).to eq([a.id])
    expect(response.parsed_body["buckets"]).to eq([{ "minute" => 1, "count" => 1 }])
  end

  it "separates exact minute boundaries" do
    a = row(59_999)
    b = row(60_000)
    get endpoint, params: { from_ms: 0, to_ms: 60_000, include_buckets: false }
    expect(response.parsed_body["danmaku"].map { |r| r["id"] }).to eq([a.id])
    expect(response.parsed_body["buckets"]).to be_nil
    get endpoint, params: { from_ms: 60_000, to_ms: 120_000 }
    expect(response.parsed_body["danmaku"].map { |r| r["id"] }).to eq([b.id])
  end

  it "does not truncate a dense minute across cursor pages" do
    now = Time.zone.now
    VideoRoom::Danmaku.insert_all!(
      (0..2000).map do |i|
        {
          topic_id: topic.id,
          user_id: user.id,
          body: "dense",
          at_ms: 1000,
          created_at: now,
          updated_at: now,
        }
      end,
    )
    get endpoint
    data = response.parsed_body
    expect(data["danmaku"].length).to eq(2000)
    cursor = data["next_cursor"]
    get endpoint,
        params: {
          snapshot_id: data["snapshot_id"],
          after_ms: cursor["at_ms"],
          after_id: cursor["id"],
        }
    expect(response.parsed_body["danmaku"].length).to eq(1)
  end

  it "rejects invalid ranges" do
    [{ from_ms: -1 }, { from_ms: "x" }, { from_ms: 10, to_ms: 9 }, { after_id: 1 }].each do |params|
      get endpoint, params: params
      expect(response.status).to eq(400)
    end
  end
end
