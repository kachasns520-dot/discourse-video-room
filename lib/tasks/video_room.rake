# frozen_string_literal: true

# 运维用的回填任务。
#
# 为什么要走 rake 而不是 rails runner：
#   这个站是 production 容器，rails runner 起不来（库名来自 application.rb 的 monkey patch，
#   config/database.yml 里没有 production 段）。rake 走的是同一套环境，能正常连库。
#
#   rake video_room:sync_episodes   重解析视频分类里每一帖的分集标题 / 封面
#   rake video_room:fetch_covers    把还缺的 B 站封面抓回来
#
# 两个都不改正文，只写 video_room_episodes。可重复跑。
namespace :video_room do
  def video_room_category_ids
    [
      SiteSetting.video_room_category.to_s,
      SiteSetting.video_room_danmaku_categories.to_s,
    ].flat_map { |value| value.to_s.split("|") }.reject(&:blank?).map(&:to_i)
  end

  desc "重解析视频分类里每一帖的分集标题与封面"
  task sync_episodes: :environment do
    configured = video_room_category_ids
    abort "没有配置视频分类（video_room_category）" if configured.empty?

    child_ids = Category.where(parent_category_id: configured).pluck(:id)
    category_ids = (configured + child_ids).uniq
    topic_ids = Topic.where(category_id: category_ids).pluck(:id)

    puts "类别 #{category_ids.inspect}，帖子 #{topic_ids.size} 个"

    changed = 0
    topic_ids.each do |tid|
      topic = Topic.find_by(id: tid)
      next if topic.nil?

      cooked = Post.where(topic_id: tid, post_number: 1).pick(:cooked)
      next if cooked.blank?

      before = VideoRoom::Episode.where(topic_id: tid).pluck(:position, :title).to_h
      VideoRoom::EpisodeSync.sync!(topic, cooked)
      after = VideoRoom::Episode.where(topic_id: tid).pluck(:position, :title).to_h

      gained = after.count { |pos, title| title.present? && before[pos].blank? }
      next if gained.zero?

      changed += 1
      puts "  帖子 #{tid}：补上 #{gained} 个标题"
    end

    puts "有改进的帖子：#{changed} 个"
    puts "仍无标题：#{VideoRoom::Episode.where(title: [nil, ""]).count} 条"
  end

  desc "抓回还缺的 B 站封面（每次最多 80 条）"
  task fetch_covers: :environment do
    root = Rails.public_path.to_s
    present = ->(url) do
      next false if url.blank?
      next true if url.start_with?("http")
      File.exist?(File.join(root, url))
    end

    # 「地址在、文件没了」也算缺：没人引用的上传会被清理任务删掉，
    # 只剩一条指向空文件的地址。只查 cover_url 为空的话这批永远补不回来。
    missing = []
    VideoRoom::Episode
      .where(kind: VideoRoom::Episode::COVER_KINDS)
      .find_each do |episode|
        missing << episode unless present.call(episode.cover_url)
        break if missing.size >= 80
      end
    puts "缺封面 #{missing.size} 条"

    got = 0
    missing.each do |episode|
      episode.update_columns(cover_url: nil) unless present.call(episode.cover_url)

      post = ::Post.find_by(topic_id: episode.topic_id, post_number: 1)
      cover =
        VideoRoom::CoverFetcher.fetch_for_video!(
          kind: episode.kind,
          video_id: episode.video_id,
          post: post,
        )
      next if cover.blank?

      VideoRoom::EpisodeSync.apply_cover!(
        topic_id: episode.topic_id,
        video_id: episode.video_id,
        cover_url: cover,
      )
      got += 1
      puts "  #{episode.video_id} -> #{cover}"
    end
    puts "抓到 #{got} 张"

    # 帖子封面：文件没了就用本帖第一张好的分集封面顶上
    fixed = 0
    VideoRoom::TopicMeta.find_each do |meta|
      next if present.call(meta.cover_url)

      first =
        VideoRoom::Episode
          .where(topic_id: meta.topic_id)
          .where.not(cover_url: [nil, ""])
          .to_a
          .find { |episode| present.call(episode.cover_url) }

      if first
        meta.update_columns(cover_url: first.cover_url)
        fixed += 1
      elsif meta.cover_url.present?
        meta.update_columns(cover_url: nil)
      end
    end
    puts "修好帖子封面 #{fixed} 张"

    left =
      VideoRoom::Episode
        .where(kind: VideoRoom::Episode::COVER_KINDS)
        .to_a
        .count { |ep| !present.call(ep.cover_url) }
    puts "仍缺 #{left} 条"
  end
end
