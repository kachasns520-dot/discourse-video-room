# frozen_string_literal: true

module ::VideoRoom
  # 挂到核心 Topic 上的关联。
  #
  # 为什么不直接在序列化器里 `TopicMeta.find_by(topic_id:)`：
  # 列表一页 30 条就是 30 次 SQL，而 core 的 TopicList 已经用
  # ActiveRecord::Associations::Preloader 批量预载过一次关联，
  # 只有挂成 Topic 自己的关联才能吃到那次 preload。
  # 官方 discourse-solved 也是同一个做法（DiscourseSolved::TopicExtension）。
  module TopicExtension
    extend ActiveSupport::Concern

    prepended do
      has_one :video_room_topic_meta,
              class_name: "VideoRoom::TopicMeta",
              foreign_key: :topic_id,
              dependent: :destroy
      has_many :video_room_episodes,
               class_name: "VideoRoom::Episode",
               foreign_key: :topic_id,
               dependent: :delete_all
    end
  end
end
