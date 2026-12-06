# frozen_string_literal: true

module ::VideoRoom
  # 删一条弹幕。本人只能在撤销窗口内删自己那条，员工任何时候都能删。
  #
  # 查找一定要带上 topic_id 与 video_index：路由里那两段是调用方给的范围，
  # 只按 danmaku_id 找的话，拿一个自己能看到的话题 URL 配别处的弹幕 id
  # 就能绕开那个话题的可见性检查。
  class DeleteDanmaku
    include Service::Base

    params do
      attribute :danmaku_id, :integer
      attribute :topic_id, :integer
      attribute :video_index, :integer
      validates :danmaku_id, presence: true
      validates :topic_id, presence: true
      validates :video_index, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
    end

    model :danmaku
    policy :can_delete

    step :trash

    private

    def fetch_danmaku(params:)
      Danmaku.alive.find_by(
        id: params.danmaku_id,
        topic_id: params.topic_id,
        video_index: params.video_index.to_i,
      )
    end

    def can_delete(guardian:, danmaku:)
      Permissions.can_delete?(guardian: guardian, danmaku: danmaku)
    end

    def trash(danmaku:)
      danmaku.trash!
    end
  end
end
