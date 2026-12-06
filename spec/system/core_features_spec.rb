# frozen_string_literal: true

# 官方插件骨架自带的冒烟测试：装上本插件后，核心的登录、主题、回复这些功能仍然正常。
# 每个 QUnit / RSpec 全套之外单独跑这个文件也能跑（需要在 selenium 环境里）。
#
# 要跳过其中某一项时用：
#   it_behaves_like "having working core features", skip_examples: %i[login likes]
#
# 可用关键字：login, likes, profile, topics, topics:read, topics:reply, topics:create,
# search, search:quick_search, search:full_page
#
# 说明见 https://meta.discourse.org/t/-/361381
RSpec.describe "Core features" do
  before { enable_current_plugin }

  it_behaves_like "having working core features"
end
