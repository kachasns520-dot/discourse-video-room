# frozen_string_literal: true

# 弹幕的审核对象。故意做得很小：员工只需要「删掉这条」或「留着」两个动作。
class ReviewableVideoRoomDanmaku < Reviewable
  include ReviewableActionBuilder

  def self.additional_args(params)
    {}
  end

  def serializer
    ReviewableVideoRoomDanmakuSerializer
  end

  def self.action_aliases
    { agree_and_keep_hidden: :agree_and_delete }
  end

  # 审核动作文案的命名空间由 type_source 决定（discourse_video_room.reviewables.actions.*）。
  # 核心按「插件此刻是否启用」来推算，插件总开关关着时创建的审核项会被写成 unknown，
  # 之后打开 /review 就到处 translation missing；这里直接写死成插件名。
  def set_type_source
    self.type_source = "discourse-video-room"
  end

  def danmaku
    @danmaku ||= VideoRoom::Danmaku.find_by(id: target_id)
  end

  def flagged_by_user_ids
    @flagged_by_user_ids ||= reviewable_scores.map(&:user_id)
  end

  def post
    nil
  end

  def build_combined_actions(actions, guardian, args)
    return unless pending?
    return build_action(actions, :ignore, icon: "up-right-from-square") if danmaku.blank?

    # 四个动作平铺，不套 bundle：套了之后核心会把 bundle 里的动作过滤掉，
    # 结果前端一个按钮都不显示（实测）。
    if danmaku.pending_review?
      build_action(actions, :agree_and_publish, icon: "check")
      build_action(actions, :agree_and_delete, icon: "trash-can")
    elsif danmaku.deleted_at.present?
      build_action(actions, :agree_and_restore, icon: "far-eye")
    else
      build_action(actions, :agree_and_delete, icon: "trash-can")
    end

    build_action(actions, :disagree, icon: "far-eye")
    build_action(actions, :ignore, icon: "xmark")
  end

  def perform_agree_and_publish(performed_by, args)
    agree do
      danmaku.update!(pending_review: false)
      VideoRoom::CreateDanmaku.publish_public(danmaku)
    end
  end

  def perform_agree_and_delete(performed_by, args)
    agree do
      danmaku.trash!
      danmaku.update!(pending_review: false) if danmaku.pending_review?
    end
  end

  def perform_agree_and_restore(performed_by, args)
    agree do
      danmaku.recover!
      next unless danmaku.pending_review?

      danmaku.update!(pending_review: false)
      VideoRoom::CreateDanmaku.publish_public(danmaku)
    end
  end

  def perform_disagree(performed_by, args)
    disagree(performed_by)
  end

  def perform_ignore(performed_by, args)
    ignore
  end

  private

  def agree
    yield if block_given?
    create_result(:success, :approved) do |result|
      result.update_flag_stats = { status: :agreed, user_ids: flagged_by_user_ids }
      result.recalculate_score = true
    end
  end

  def disagree(performed_by)
    create_result(:success, :rejected) do |result|
      result.update_flag_stats = { status: :disagreed, user_ids: flagged_by_user_ids }
      result.recalculate_score = true
    end
  end

  def ignore
    yield if block_given?
    create_result(:success, :ignored) do |result|
      result.update_flag_stats = { status: :ignored, user_ids: flagged_by_user_ids }
    end
  end
end
