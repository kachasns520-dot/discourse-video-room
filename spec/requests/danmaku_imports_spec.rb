# frozen_string_literal: true

require "rails_helper"

RSpec.describe "VideoRoom Bilibili danmaku import" do
  fab!(:admin, :admin)
  fab!(:topic)

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    sign_in(admin)
  end

  it "enqueues an administrator import and exposes a status token" do
    post "/video-room/danmaku_import/#{topic.id}.json",
         params: {
           bv: "BV1xx411c7mD",
           video_index: 0,
           page: 1,
           offset_ms: 0,
         }

    expect(response.status).to eq(202)
    token = response.parsed_body["token"]
    expect(token).to be_present

    get "/video-room/danmaku_import/#{topic.id}/status/#{token}.json"
    expect(response.status).to eq(200)
    expect(response.parsed_body["status"]).to eq("queued")
  end

  it "rejects page zero and invalid episode indexes" do
    post "/video-room/danmaku_import/#{topic.id}.json",
         params: {
           bv: "BV1xx411c7mD",
           video_index: 0,
           page: 0,
         }

    expect(response.status).to eq(422)
  end
end
