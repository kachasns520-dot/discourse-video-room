# frozen_string_literal: true

module ::VideoRoom
  # 弹幕的权限判定集中在这一处。
  # 控制器用它决定按钮亮不亮，服务对象用它决定发不发得出去 —— 两边必须同一条规则，
  # 否则会出现「按钮亮着、提交被拒」或反过来「能发的人按钮是灰的」。
  module Permissions
    module_function

    # 分类白名单：留空表示所有分类都允许。
    def allowed_category_ids
      SiteSetting.video_room_danmaku_categories.to_s.split("|").map(&:to_i).reject(&:zero?)
    end

    def category_allows_danmaku?(category_id)
      ids = allowed_category_ids
      return true if ids.empty?
      ids.include?(category_id.to_i)
    end

    # 彩色弹幕：员工默认可以，其余按群组白名单。
    def can_use_color?(guardian)
      user = guardian.user
      return false if user.nil?
      return true if guardian.is_staff?

      group_ids = SiteSetting.video_room_danmaku_colored_groups_map
      return false if group_ids.blank?

      user.in_any_groups?(group_ids)
    end

    # 能不能在这个话题下发弹幕：登录、看得见话题、能回复该话题、信任等级达标、分类允许。
    def can_send?(guardian:, topic:)
      user = guardian.user
      return false if user.nil? || topic.nil?
      return false unless guardian.can_see?(topic)
      return false unless guardian.can_create_post_on_topic?(topic)
      return false if user.trust_level < SiteSetting.video_room_danmaku_min_trust_level
      category_allows_danmaku?(topic.category_id)
    end

    # 能不能删这一条：员工随时；本人只在撤销窗口内。
    def can_delete?(guardian:, danmaku:, window_seconds: nil)
      user = guardian.user
      return false if user.nil?
      return true if guardian.is_staff?
      return false unless danmaku.user_id == user.id

      window = window_seconds || Danmaku::UNDO_WINDOW_SECONDS
      danmaku.created_at.present? && danmaku.created_at > window.seconds.ago
    end
  end
end
