# frozen_string_literal: true

module ::VideoRoom
  # 找出「整段只有一个视频地址」的段落，给它打上标记。
  #
  # 为什么在服务端做（post_process_cooked）而不是前端事后找 DOM：
  #   1. 这时候正文已经烘焙完，标记跟着 cooked 一起落库与缓存，
  #      每个访客不用再各自扫描一遍；前端只按 class 隐藏，不做任何 DOM 改造。
  #   2. 判据与识别视频共用同一个 VideoHosts.video_source?，两边不会漂。
  #
  # 只标记、不删内容：段落仍留在 cooked 里（可选中、可复制），
  # 视频页用一条 CSS 把它藏起来即可。
  #
  # 三种形态都要认（正文里实际出现过的）：
  #   1. 播放器节点本身（iframe / video / onebox 卡片）
  #   2. 链接形态：<a href="...mp4">…</a>，去掉链接后没剩文字
  #   3. 纯文本形态：核心 onebox 解析失败时把地址当普通文字留下来，
  #      这时段落里根本没有 <a>，只有一串 URL
  #
  # 带说明文字的段落一个字都不动：去掉地址之后只要还剩任何可见文字，
  # 就说明这段话是在讲什么，不是在单纯贴地址。
  module SourceLine
    CANDIDATE = "p, li, div"

    # 一段里只剩视频地址：可选的 <br>、空白、以及一个或多个视频地址
    ADDRESS_ONLY =
      %r{
      \A
      (?:[\s\u00A0]|<br\s*/?>)*
      (?:
        https?://[^\s<>]+
        (?:[\s\u00A0]|<br\s*/?>)*
      )+
      \z
    }ix

    def self.mark!(doc)
      return if doc.nil?

      doc
        .css(CANDIDATE)
        .each do |node|
          next if node["class"].to_s.include?("kpv-source-line")
          next unless bare_video_address?(node)

          classes = node["class"].to_s.split
          classes << "kpv-source-line"
          node["class"] = classes.join(" ")
        end
    end

    def self.bare_video_address?(node)
      # 播放器本体（iframe / video / onebox 卡片）：整段都是内容，不是说明
      return true if node.at_css("iframe, video, .video-placeholder-container")

      # 先看链接形态：所有链接都是视频地址、且去掉链接后没有文字
      anchors = node.css("a[href]")
      if anchors.any?
        if anchors.all? { |a| ::VideoRoom::VideoHosts.video_source?(a["href"]) } &&
             text_without_media(node).empty?
          return true
        end
      end

      # 再看纯文本形态：整段就是一个（或多个）视频地址
      text = text_without_media(node)
      return false if text.empty?

      # 要求至少有一个地址真的是视频文件，避免把普通网址当视频收掉
      has_video_url =
        text.scan(%r{https?://[^\s<>]+}).any? { |url| ::VideoRoom::VideoHosts.video_source?(url) }
      has_video_url && text.match?(ADDRESS_ONLY)
    end

    # 去掉链接、媒体节点与 onebox 卡片之后剩下的文字。
    #
    # onebox 卡片本身（包括它自带的那段「视频播放量 …」摘要）不算说明文字：
    # 那是核心从外站抓来的元数据，视频页上由播放器承担同样的信息。
    def self.text_without_media(node)
      clone = node.dup
      clone.css("a, iframe, video, .video-placeholder-container, .onebox").remove
      clone.text.gsub(/[[:space:]]/, "").gsub("\u00A0", "")
    end
  end
end
