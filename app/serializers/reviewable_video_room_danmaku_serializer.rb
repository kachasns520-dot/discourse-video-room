# frozen_string_literal: true

require_dependency "reviewable_serializer"

class ReviewableVideoRoomDanmakuSerializer < ReviewableSerializer
  payload_attributes :danmaku_body, :reason
  attributes :target_id, :danmaku_body, :topic_title

  def created_from_flag?
    true
  end

  def danmaku_body
    object.payload&.dig("danmaku_body")
  end

  def topic_title
    object.topic&.title
  end

  def include_target_created_at?
    true
  end

  # 核心会把 target_type 原样发成 "VideoRoom::Danmaku"，前端 store 拿这个名字
  # hydrate 关联记录时会报 fullName 非法，整个 /review 挂掉；核心还会额外塞一个
  # "videoroom::danmaku_id" 键，前端同样当成关联名去查。两个都清掉，
  # 弹幕内容走 payload，target 只留一个前端认识的占位。
  def attributes
    super.tap do |data|
      data.delete(:"videoroom::danmaku_id")
      data[:target_type] = "Post"
      data[:target_id] = nil
    end
  end
end
