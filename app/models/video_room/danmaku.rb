# frozen_string_literal: true

module ::VideoRoom
  class Danmaku < ActiveRecord::Base
    self.table_name = "video_room_danmakus"

    # 数据库里存整数（0/1/2），对外只出现名字，前端不用记数字。
    STYLE_NAMES = %w[scroll top bottom].freeze
    SIZE_LIMIT = 200
    # 本人删除的撤销窗口；超过这个时间只能由员工删。
    UNDO_WINDOW_SECONDS = 300
    # 白色人人可用，其余颜色按群组白名单。
    COLORS = %w[
      #ffffff
      #ff5722
      #ff9800
      #ffeb3b
      #4caf50
      #00bcd4
      #2196f3
      #9c27b0
      #e91e63
      #f48fb1
    ].freeze
    FREE_COLOR = "#ffffff"

    belongs_to :user
    belongs_to :topic

    scope :alive, -> { where(deleted_at: nil) }
    # 公开读取只看已放行的：命中「需要审核」词的那批还没进审核队列。
    scope :approved, -> { alive.where(pending_review: false) }
    scope :for_clip,
          ->(topic_id, video_index) do
            approved.where(topic_id: topic_id, video_index: video_index).order(:at_ms)
          end
    # 按播放进度分段取：热门视频的后半段不会被截断。
    scope :for_range, ->(from_ms, to_ms) { where(at_ms: from_ms...to_ms).order(:at_ms, :id) }

    validates :body, presence: true, length: { maximum: SIZE_LIMIT }
    validates :topic_id, :user_id, numericality: { only_integer: true, greater_than: 0 }
    validates :video_index, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
    validates :at_ms, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
    validates :style, inclusion: { in: (0...STYLE_NAMES.size).to_a }
    validates :color, format: { with: /\A#[0-9a-f]{6}\z/i }

    def self.normalize_style(value)
      index = STYLE_NAMES.index(value.to_s)
      index || 0
    end

    def self.style_name(value)
      STYLE_NAMES[value.to_i] || STYLE_NAMES[0]
    end

    # 颜色不在调色板里、或没有彩色权限，一律退回白色。
    def self.normalize_color(value, allow_color:)
      color = value.to_s.strip.downcase
      color = FREE_COLOR if COLORS.exclude?(color)
      allow_color || color == FREE_COLOR ? color : FREE_COLOR
    end

    def style_name
      self.class.style_name(style)
    end

    def deleted?
      deleted_at.present?
    end

    # MessageBus 推出去的那一份。字段与控制器 serialize 一致，
    # 少两个按人算的（can_delete / is_mine）——那两个推送方不知道收件人。
    def as_public_json
      {
        id: id,
        body: body,
        at_ms: at_ms,
        style: style_name,
        color: color,
        username: user&.username,
        name: user&.name,
        avatar_template: user&.avatar_template,
        created_at: created_at&.iso8601,
      }
    end

    def trash!
      update!(deleted_at: Time.zone.now)
    end

    def recover!
      update!(deleted_at: nil)
    end
  end
end

# == Schema Information
#
# Table name: video_room_danmakus
#
#  id                 :bigint           not null, primary key
#  at_ms              :integer          default(0), not null
#  body               :string(200)      not null
#  color              :string(7)        default("#ffffff"), not null
#  deleted_at         :datetime
#  pending_review     :boolean          default(FALSE), not null
#  source_fingerprint :string
#  source_kind        :string
#  source_page        :integer
#  source_uid         :string
#  source_user_hash   :string
#  style              :integer          default(0), not null
#  video_index        :integer          default(0), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  source_video_id    :string
#  topic_id           :integer          not null
#  user_id            :integer          not null
#
# Indexes
#
#  idx_video_room_danmaku_lookup         (topic_id,video_index,at_ms)
#  idx_video_room_danmaku_pending        (topic_id,video_index,pending_review)
#  idx_vr_danmaku_source_uid             (topic_id,source_video_id,source_uid) UNIQUE WHERE (source_uid IS NOT NULL)
#  index_video_room_danmakus_on_user_id  (user_id)
#
