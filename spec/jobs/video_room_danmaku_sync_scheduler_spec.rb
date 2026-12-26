# frozen_string_literal: true

require "rails_helper"

RSpec.describe Jobs::VideoRoomDanmakuSyncScheduler do
  fab!(:topic)
  fab!(:staff, :admin)

  let!(:subscription) do
    VideoRoom::DanmakuSyncSubscription.create!(
      topic_id: topic.id,
      video_index: 0,
      bvid: "BV1aUsH6jEAV",
      page: 1,
      offset_ms: 0,
      enabled: true,
      next_sync_at: 1.minute.ago,
      created_by_id: staff.id,
    )
  end

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    VideoRoom::BilibiliDanmaku.reset_circuit!
  end

  after { VideoRoom::BilibiliDanmaku.reset_circuit! }

  it "schedules due subscriptions" do
    described_class.new.execute({})

    expect(subscription.reload.next_sync_at).to be > 4.minutes.from_now
  end

  it "does nothing when the plugin feature is disabled" do
    SiteSetting.video_room_enabled = false
    before_time = subscription.next_sync_at

    described_class.new.execute({})

    expect(subscription.reload.next_sync_at).to eq_time(before_time)
  end

  it "does nothing when the bilibili circuit breaker is open" do
    VideoRoom::BilibiliDanmaku::CIRCUIT_THRESHOLD.times do
      VideoRoom::BilibiliDanmaku.record_failure!
    end
    before_time = subscription.next_sync_at

    described_class.new.execute({})

    expect(subscription.reload.next_sync_at).to eq_time(before_time)
  end

  it "deletes sync runs older than 30 days" do
    subscription.update_columns(enabled: false)
    old_run =
      VideoRoom::DanmakuSyncRun.create!(
        subscription_id: subscription.id,
        status: "done",
        started_at: 40.days.ago,
      )
    old_run.update_columns(created_at: 40.days.ago)
    new_run =
      VideoRoom::DanmakuSyncRun.create!(
        subscription_id: subscription.id,
        status: "done",
        started_at: Time.zone.now,
      )

    described_class.new.execute({})

    expect(VideoRoom::DanmakuSyncRun.where(id: old_run.id)).to be_empty
    expect(VideoRoom::DanmakuSyncRun.where(id: new_run.id)).to exist
  end
end
