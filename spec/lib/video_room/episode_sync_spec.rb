# frozen_string_literal: true

require "rails_helper"

RSpec.describe VideoRoom::EpisodeSync do
  fab!(:topic)

  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_danmaku_enabled = true
    SiteSetting.video_room_allowed_video_hosts = "media.example.com"
  end

  it "keeps same-site and allowlisted file episodes and drops private or external ones" do
    cooked = <<~HTML
      <video><source src="/uploads/a.mp4"></video>
      <video><source src="https://media.example.com/b.mp4"></video>
      <video><source src="http://169.254.169.254/latest/meta-data/c.mp4"></video>
      <video poster="http://127.0.0.1:9/x.jpg"><source src="/uploads/d.mp4"></video>
      <video poster="https://evil.example/x.jpg"><source src="https://evil.example/e.mp4"></video>
    HTML

    described_class.sync!(topic, cooked)

    rows = VideoRoom::Episode.where(topic_id: topic.id).order(:position)
    expect(rows.map(&:video_id)).to eq(
      %w[/uploads/a.mp4 https://media.example.com/b.mp4 /uploads/d.mp4],
    )
    expect(rows.last.cover_url).to be_nil
  end

  it "clears episodes when the post no longer contains an allowed video" do
    described_class.sync!(topic, '<video><source src="/uploads/a.mp4"></video>')
    expect(VideoRoom::Episode.where(topic_id: topic.id).count).to eq(1)

    described_class.sync!(topic, '<video><source src="http://127.0.0.1:9/x.mp4"></video>')

    expect(VideoRoom::Episode.where(topic_id: topic.id).count).to eq(0)
  end

  it "keeps a same-site poster for a file episode" do
    described_class.sync!(
      topic,
      '<video poster="/uploads/p.jpg"><source src="/uploads/a.mp4"></video>',
    )

    expect(VideoRoom::Episode.find_by(topic_id: topic.id).cover_url).to eq("/uploads/p.jpg")
  end
end
