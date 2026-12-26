# frozen_string_literal: true

require "rails_helper"

RSpec.describe VideoRoom::SafeHttp do
  describe ".blocked_ip?" do
    %w[
      127.0.0.1
      10.1.2.3
      172.16.0.5
      192.168.1.1
      169.254.169.254
      100.64.0.1
      0.0.0.0
      ::1
      fc00::1
      fe80::1
      ::ffff:127.0.0.1
    ].each do |ip|
      it "blocks #{ip}" do
        expect(described_class.blocked_ip?(ip)).to eq(true)
      end
    end

    %w[8.8.8.8 1.1.1.1 2606:4700:4700::1111].each do |ip|
      it "allows #{ip}" do
        expect(described_class.blocked_ip?(ip)).to eq(false)
      end
    end
  end

  describe ".host_allowed?" do
    it "matches exact hosts and subdomain suffixes only" do
      expect(described_class.host_allowed?("i0.hdslb.com", %w[hdslb.com])).to eq(true)
      expect(described_class.host_allowed?("api.bilibili.com", %w[api.bilibili.com])).to eq(true)
      expect(described_class.host_allowed?("evil-hdslb.com", %w[hdslb.com])).to eq(false)
      expect(described_class.host_allowed?("hdslb.com.evil.test", %w[hdslb.com])).to eq(false)
    end
  end

  describe ".get" do
    it "rejects hosts that are not on the allowlist" do
      expect do
        described_class.get("https://evil.example/x", ua: "ua", allowed_hosts: %w[bilibili.com])
      end.to raise_error(VideoRoom::SafeHttp::BlockedError, /host not allowed/)
    end

    it "rejects non-http schemes and credentials" do
      expect do
        described_class.get("file:///etc/passwd", ua: "ua", allowed_hosts: %w[bilibili.com])
      end.to raise_error(VideoRoom::SafeHttp::BlockedError)
      expect do
        described_class.get(
          "https://user:pass@api.bilibili.com/x",
          ua: "ua",
          allowed_hosts: %w[bilibili.com],
        )
      end.to raise_error(VideoRoom::SafeHttp::BlockedError, /userinfo/)
    end

    it "rejects an allowlisted host that resolves to a private address" do
      allow(Resolv).to receive(:getaddresses).with("api.bilibili.com").and_return(["127.0.0.1"])

      expect do
        described_class.get("https://api.bilibili.com/x", ua: "ua", allowed_hosts: %w[bilibili.com])
      end.to raise_error(VideoRoom::SafeHttp::BlockedError, /blocked address/)
    end

    it "rejects an allowlisted host when any resolved address is private" do
      allow(Resolv).to receive(:getaddresses).with("api.bilibili.com").and_return(
        %w[8.8.8.8 169.254.169.254],
      )

      expect do
        described_class.get("https://api.bilibili.com/x", ua: "ua", allowed_hosts: %w[bilibili.com])
      end.to raise_error(VideoRoom::SafeHttp::BlockedError, /blocked address/)
    end

    it "aborts while streaming once the size limit is exceeded" do
      allow(Resolv).to receive(:getaddresses).with("api.bilibili.com").and_return(["8.8.8.8"])
      response = Net::HTTPOK.new("1.1", "200", "OK")
      allow(response).to receive(:read_body).and_yield("x" * 2048)
      allow_any_instance_of(Net::HTTP).to receive(:request).and_yield(response)

      expect do
        described_class.get(
          "https://api.bilibili.com/x",
          ua: "ua",
          allowed_hosts: %w[bilibili.com],
          max_bytes: 1024,
        )
      end.to raise_error(VideoRoom::SafeHttp::TooLargeError)
    end

    it "returns the body for a valid response" do
      allow(Resolv).to receive(:getaddresses).with("api.bilibili.com").and_return(["8.8.8.8"])
      response = Net::HTTPOK.new("1.1", "200", "OK")
      allow(response).to receive(:read_body).and_yield("hello")
      allow_any_instance_of(Net::HTTP).to receive(:request).and_yield(response)

      result =
        described_class.get(
          "https://api.bilibili.com/x",
          ua: "ua",
          allowed_hosts: %w[bilibili.com],
          max_bytes: 1024,
        )

      expect(result.ok?).to eq(true)
      expect(result.body).to eq("hello")
    end
  end
end
