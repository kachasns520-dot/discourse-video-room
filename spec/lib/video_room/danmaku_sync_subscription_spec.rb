# frozen_string_literal: true

require "rails_helper"

RSpec.describe VideoRoom::DanmakuSyncSubscription do
  fab!(:topic)

  def create_subscription(empty: 0, enabled: true, episode_id: nil)
    described_class.create!(
      topic_id: topic.id,
      episode_id:,
      video_index: 0,
      bvid: "BV1xx411c7mD",
      page: 1,
      offset_ms: 0,
      enabled:,
      next_sync_at: Time.zone.now,
      consecutive_empty_runs: empty,
      created_by_id: Fabricate(:admin).id,
    )
  end

  it "backs off after an empty run and stops after eight" do
    subscription = create_subscription(empty: 0)
    subscription.schedule_next!(new_count: 0, empty: true)
    expect(subscription.reload.next_sync_at).to be_within(2.seconds).of(5.minutes.from_now)

    subscription.update_columns(consecutive_empty_runs: 7)
    subscription.schedule_next!(new_count: 0, empty: true)
    expect(subscription.reload.enabled).to eq(false)
    expect(subscription.disabled_reason).to eq("no_new_danmaku")
  end

  it "resets the empty counter after new rows" do
    subscription = create_subscription(empty: 4)
    subscription.schedule_next!(new_count: 3, empty: false)
    expect(subscription.reload.consecutive_empty_runs).to eq(0)
    expect(subscription.next_sync_at).to be_within(2.seconds).of(5.minutes.from_now)
  end

  it "disables on a 404" do
    subscription = create_subscription
    subscription.schedule_next!(new_count: 0, empty: true, error: "missing", http_status: 404)
    expect(subscription.reload.enabled).to eq(false)
    expect(subscription.disabled_reason).to eq("video_not_found")
  end

  describe ".reconcile_topic!" do
    def create_target(kind:, video_id:)
      VideoRoom::Episode.create!(topic_id: topic.id, position: 0, kind:, video_id:)
    end

    it "keeps a YouTube target subscription even when the BV differs from the target video id" do
      create_target(kind: "youtube", video_id: "dQw4w9WgXcQ")
      subscription = create_subscription

      described_class.reconcile_topic!(topic)

      expect(subscription.reload.enabled).to eq(true)
      expect(subscription.disabled_reason).to be_nil
      expect(subscription.episode_id).to eq(
        VideoRoom::Episode.find_by(topic_id: topic.id, position: 0).id,
      )
    end

    it "keeps a local m3u8 target subscription when its playback URL changes" do
      episode = create_target(kind: "file", video_id: "/old/master.m3u8")
      subscription = create_subscription(episode_id: episode.id)

      episode.update!(video_id: "/new/master.m3u8")
      described_class.reconcile_topic!(topic)

      expect(subscription.reload.enabled).to eq(true)
      expect(subscription.episode_id).to eq(episode.id)
    end

    it "disables the subscription only after the target episode is deleted" do
      episode = create_target(kind: "file", video_id: "/old/master.m3u8")
      subscription = create_subscription(episode_id: episode.id)
      episode.destroy!

      described_class.reconcile_topic!(topic)

      expect(subscription.reload.enabled).to eq(false)
      expect(subscription.disabled_reason).to eq("video_changed")
    end

    it "re-enables a subscription that was wrongly disabled by the old target-kind check" do
      episode = create_target(kind: "youtube", video_id: "dQw4w9WgXcQ")
      subscription = create_subscription(episode_id: episode.id)
      subscription.update_columns(
        enabled: false,
        disabled_reason: "video_changed",
        next_sync_at: nil,
      )

      described_class.reconcile_topic!(topic)

      expect(subscription.reload.enabled).to eq(true)
      expect(subscription.disabled_reason).to be_nil
    end
  end

  it "exposes an enabled scope used by the scheduler" do
    subscription = create_subscription

    expect(described_class.enabled).to include(subscription)
  end
end
