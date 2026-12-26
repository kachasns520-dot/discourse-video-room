# frozen_string_literal: true

require "rails_helper"

RSpec.describe VideoRoom::BilibiliDanmaku do
  describe ".parse" do
    it "keeps dmid and user hash from the XML p attribute" do
      xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <i><d p="1.5,1,25,16777215,1700000000,0,userHash,2245280544785072128,10">hello</d></i>
      XML

      entry = described_class.parse(xml).first
      expect(entry[:at_ms]).to eq(1500)
      expect(entry[:user_hash]).to eq("userHash")
      expect(entry[:dmid]).to eq("2245280544785072128")
      expect(entry[:body]).to eq("hello")
    end
  end

  describe ".parse_segment" do
    def varint(value)
      bytes = []
      loop do
        byte = value & 0x7F
        value >>= 7
        if value.positive?
          bytes << (byte | 0x80)
        else
          bytes << byte
          break
        end
      end
      bytes.pack("C*")
    end

    def field(number, payload)
      (varint((number << 3) | 2) + varint(payload.bytesize) + payload).b
    end

    def number_field(number, value)
      (varint(number << 3) + varint(value)).b
    end

    it "decodes segmented protobuf danmaku with dmid and timing" do
      elem = [
        number_field(1, 123_456),
        number_field(2, 1500),
        number_field(3, 5),
        number_field(5, 0xFFFFFF),
        field(6, "userhash"),
        field(7, "hello"),
        number_field(8, 1_700_000_000),
        field(12, "123456"),
      ].join
      reply = field(1, elem)

      rows = described_class.parse_segment(reply)

      expect(rows.length).to eq(1)
      expect(rows.first).to include(
        at_ms: 1500,
        style: described_class::STYLE_TOP,
        color: "#ffffff",
        dmid: "123456",
        body: "hello",
      )
    end

    it "deduplicates overlap between XML and segmented results by dmid" do
      a = { dmid: "1", at_ms: 1000, body: "a" }
      b = { dmid: "2", at_ms: 2000, body: "b" }
      expect(described_class.merge_entries([a], [a, b])).to eq([a, b])
    end
  end

  describe "circuit breaker" do
    before { described_class.reset_circuit! }
    after { described_class.reset_circuit! }

    it "opens after repeated failures and closes on reset" do
      expect(described_class.circuit_open?).to eq(false)

      described_class::CIRCUIT_THRESHOLD.times { described_class.record_failure! }

      expect(described_class.circuit_open?).to eq(true)

      described_class.reset_circuit!
      expect(described_class.circuit_open?).to eq(false)
    end
  end
end
