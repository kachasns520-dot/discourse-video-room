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
end
