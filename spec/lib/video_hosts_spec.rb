# frozen_string_literal: true

require "rails_helper"

RSpec.describe VideoRoom::VideoHosts do
  before { SiteSetting.video_room_allowed_video_hosts = "media.example.com" }

  it "matches exact hostnames, normalized case and trailing dots, independent of ports" do
    expect(described_class.allowed?("https://MEDIA.example.com./a.m3u8?x=1")).to eq(true)
    expect(described_class.allowed?("http://media.example.com:8080/a.mp4")).to eq(true)
  end

  it "rejects lookalikes, subdomains, credentials and invalid schemes" do
    %w[
      https://evilmedia.example.com/a.m3u8
      https://sub.media.example.com/a.m3u8
      https://media.example.com.evil/a.mp4
      https://user@media.example.com/a.mp4
      ftp://media.example.com/a.m3u8
      javascript:alert(1)
      /local.mp4
    ].each { |url| expect(described_class.allowed?(url)).to eq(false), url }
  end

  it "defaults to no external hosts" do
    SiteSetting.video_room_allowed_video_hosts = ""
    expect(described_class.allowed?("https://media.example.com/a.m3u8")).to eq(false)
  end

  describe ".allowed_media_url?" do
    it "accepts same-site relative and absolute URLs plus allowlisted hosts" do
      expect(described_class.allowed_media_url?("/uploads/a.mp4")).to eq(true)
      expect(described_class.allowed_media_url?("#{Discourse.base_url}/uploads/a.mp4")).to eq(true)
      expect(described_class.allowed_media_url?("https://media.example.com/a.mp4")).to eq(true)
    end

    it "rejects external, protocol-relative and credentialed URLs outside the allowlist" do
      %w[
        https://evil.example/a.mp4
        //evil.example/a.mp4
        https://user@media.example.com/a.mp4
        javascript:alert(1)
      ].each { |url| expect(described_class.allowed_media_url?(url)).to eq(false), url }
    end
  end

  describe ".allowed_cover_url?" do
    it "accepts only same-site URLs" do
      site_host = URI.parse(Discourse.base_url).host
      expect(described_class.allowed_cover_url?("/uploads/a.jpg")).to eq(true)
      expect(described_class.allowed_cover_url?("#{Discourse.base_url}/uploads/a.jpg")).to eq(true)
      expect(described_class.allowed_cover_url?("//#{site_host}/uploads/a.jpg")).to eq(true)
    end

    it "rejects external covers even when the host is on the video allowlist" do
      expect(described_class.allowed_cover_url?("https://media.example.com/a.jpg")).to eq(false)
      expect(described_class.allowed_cover_url?("http://127.0.0.1:9/a.jpg")).to eq(false)
      expect(described_class.allowed_cover_url?("//media.example.com/a.jpg")).to eq(false)
    end
  end
end

RSpec.describe Onebox::Engine::VideoRoomHlsOnebox do
  before do
    SiteSetting.video_room_enabled = true
    SiteSetting.video_room_allowed_video_hosts = "media.example.com"
  end

  it "wins over generic onebox and emits an escaped source without fetching remote data" do
    url = "https://media.example.com/a.M3U8?a=1&b=2"
    expect(Onebox::Matcher.new(url).oneboxed).to eq(described_class)
    html = described_class.new(url).to_html
    expect(html).to include("application/vnd.apple.mpegurl", "a=1&amp;b=2", "<video")
  end

  it "handles http and fragments" do
    expect(described_class === URI("http://media.example.com/a.m3u8#x")).to eq(true)
  end

  it "rejects disallowed hosts and disabled plugin" do
    expect(described_class === URI("https://other.example.com/a.m3u8")).to eq(false)
    SiteSetting.video_room_enabled = false
    expect(described_class === URI("https://media.example.com/a.m3u8")).to eq(false)
  end

  it "does not replace core mp4/webm engines or unrelated links" do
    %w[mp4 webm mov ogv].each do |extension|
      expect(Onebox::Matcher.new("https://media.example.com/a.#{extension}").oneboxed).to eq(
        Onebox::Engine::VideoOnebox,
      )
    end
    expect(described_class === URI("https://media.example.com/index.html")).to eq(false)
  end
end
