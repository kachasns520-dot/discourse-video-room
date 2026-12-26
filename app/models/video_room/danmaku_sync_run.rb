# frozen_string_literal: true

module ::VideoRoom
  class DanmakuSyncRun < ActiveRecord::Base
    self.table_name = "video_room_danmaku_sync_runs"
    belongs_to :subscription, class_name: "VideoRoom::DanmakuSyncSubscription"
  end
end

# == Schema Information
#
# Table name: video_room_danmaku_sync_runs
#
#  id              :bigint           not null, primary key
#  duplicate_count :integer          default(0), not null
#  error_class     :string
#  error_message   :text
#  fetched_count   :integer          default(0), not null
#  finished_at     :datetime
#  http_status     :integer
#  inserted_count  :integer          default(0), not null
#  started_at      :datetime         not null
#  status          :string           not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  subscription_id :bigint           not null
#
# Indexes
#
#  idx_vr_danmaku_sync_runs_subscription  (subscription_id,created_at)
#
