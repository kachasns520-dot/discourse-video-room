# frozen_string_literal: true

module ::VideoRoom
  # 一次管理员导入的运行状态。
  #
  # 外网拉取和写库都在后台 Job 里，前台只能靠一个短 token 轮询。
  # 不新建表：这是一次性状态，30 分钟后自然过期；真正需要持久化的
  # 弹幕已经在 video_room_danmakus 里。
  module DanmakuImportStatus
    TTL = 30.minutes

    module_function

    def key(token)
      "video_room_danmaku_import_#{token}"
    end

    def start(token, topic_id:, user_id:, video_index:, bvid:)
      write(
        token,
        "status" => "queued",
        "topic_id" => topic_id,
        "user_id" => user_id,
        "video_index" => video_index,
        "bvid" => bvid,
        "imported" => 0,
        "skipped" => 0,
        "total" => 0,
      )
    end

    def running(token, imported:)
      update(token, "status" => "running", "imported" => imported)
    end

    def done(token, imported:, skipped:, total:, cid: nil, part: nil, duration: nil)
      update(
        token,
        "status" => "done",
        "imported" => imported,
        "skipped" => skipped,
        "total" => total,
        "cid" => cid,
        "part" => part,
        "bilibili_duration" => duration,
      )
    end

    def failed(token, error)
      update(token, "status" => "failed", "error" => error.to_s)
    end

    def read(token)
      return nil if token.blank?

      Discourse.cache.read(key(token))
    end

    def update(token, attrs)
      current = read(token)
      return if current.nil?

      write(token, current.merge(attrs))
    end

    def write(token, attrs)
      Discourse.cache.write(key(token), attrs, expires_in: TTL)
    end
  end
end
