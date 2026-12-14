# frozen_string_literal: true

module ::VideoRoom
  # 弹幕允许落在哪个位置，以及最长能到哪一毫秒。
  #
  # 两处写入口（正常发弹幕、管理员导入）必须用同一套边界，否则同一集
  # 会从不同入口写进超出视频长度的脏数据。
  module VideoBounds
    MAX_AT_MS = 24 * 60 * 60 * 1000
    MAX_VIDEO_INDEX = 1_000

    module_function

    def has_episodes?(topic)
      ::VideoRoom::Episode.where(topic_id: topic.id).exists?
    end

    # 有分集时按 position 找；没有分集的老帖只允许第 0 集。
    def episode_for(topic, video_index)
      index = video_index.to_i
      return nil if index.negative? || index > MAX_VIDEO_INDEX

      if has_episodes?(topic)
        ::VideoRoom::Episode.find_by(topic_id: topic.id, position: index)
      elsif index.zero?
        nil
      end
    end

    def valid_index?(topic, video_index)
      index = video_index.to_i
      return false if index.negative? || index > MAX_VIDEO_INDEX
      return true if !has_episodes?(topic) && index.zero?

      ::VideoRoom::Episode.where(topic_id: topic.id, position: index).exists?
    end

    # 已知视频时长时用实际时长，不知道才退回 24 小时硬上限。
    def bvid_for(topic, video_index)
      episode_for(topic, video_index)&.video_id
    end

    def max_at_ms(topic, video_index)
      episode = episode_for(topic, video_index)
      duration = episode&.duration_ms.to_i
      if duration <= 0 && video_index.to_i.zero?
        duration = topic.video_room_topic_meta&.duration_ms.to_i
      end
      duration.positive? ? [duration, MAX_AT_MS].min : MAX_AT_MS
    end
  end
end
