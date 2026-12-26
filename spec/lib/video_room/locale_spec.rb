# frozen_string_literal: true

require "rails_helper"

RSpec.describe VideoRoom::Engine do
  let(:plugin_root) { Pathname.new(File.expand_path("../../..", __dir__)) }

  def flatten_keys(value, prefix = nil)
    case value
    when Hash
      value.flat_map do |key, child|
        nested = prefix ? "#{prefix}.#{key}" : key.to_s
        child.is_a?(Hash) ? flatten_keys(child, nested) : [nested]
      end
    else
      []
    end
  end

  def load_locale(name)
    YAML.load_file(plugin_root.join("config/locales", name))
  end

  it "keeps client.zh_CN.yml aligned with client.en.yml" do
    en = load_locale("client.en.yml")["en"]
    zh = load_locale("client.zh_CN.yml")["zh_CN"]

    expect(flatten_keys(zh).sort).to eq(flatten_keys(en).sort)
  end

  it "keeps server.zh_CN.yml aligned with server.en.yml" do
    en = load_locale("server.en.yml")["en"]
    zh = load_locale("server.zh_CN.yml")["zh_CN"]

    expect(flatten_keys(zh).sort).to eq(flatten_keys(en).sort)
  end

  it "defines a description for every plugin site setting" do
    settings = YAML.load_file(plugin_root.join("config/settings.yml"))["plugins"].keys
    en = load_locale("server.en.yml")["en"]["site_settings"]
    zh = load_locale("server.zh_CN.yml")["zh_CN"]["site_settings"]

    expect(settings - en.keys).to be_empty
    expect(settings - zh.keys).to be_empty
  end

  it "has a client.en entry for every video_room.* key referenced from plugin JS" do
    en =
      flatten_keys(load_locale("client.en.yml")["en"]["js"]).map do |key|
        key.delete_prefix("video_room.")
      end
    referenced =
      Dir
        .glob(plugin_root.join("assets/javascripts/**/*.{js,gjs}"))
        .flat_map { |file| File.read(file).scan(/["'](video_room\.[a-z0-9_.]+)["']/).flatten }
        .map { |key| key.delete_prefix("video_room.") }
        .uniq

    missing =
      referenced.reject { |key| en.any? { |entry| entry == key || entry.start_with?("#{key}.") } }
    expect(missing).to be_empty
  end
end
