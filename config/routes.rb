# frozen_string_literal: true

VideoRoom::Engine.routes.draw do
  get "/" => "room#index"
  get "/immersive" => "room#index"
  get "/danmaku/:topic_id/:video_index" => "danmaku#index", :defaults => { format: :json }
  post "/danmaku/:topic_id/:video_index" => "danmaku#create", :defaults => { format: :json }
  delete "/danmaku/:topic_id/:video_index/:id" => "danmaku#destroy", :defaults => { format: :json }
  post "/danmaku/:topic_id/:video_index/:id/flag" => "danmaku#flag", :defaults => { format: :json }
  post "/danmaku_import/:topic_id" => "danmaku_imports#create", :defaults => { format: :json }
  get "/danmaku_import/:topic_id/status/:token" => "danmaku_imports#status",
      :defaults => {
        format: :json,
      }
  get "/danmaku_sync/:topic_id/:video_index" => "danmaku_sync#show", :defaults => { format: :json }
  post "/danmaku_sync/:topic_id/:video_index/enable" => "danmaku_sync#enable",
       :defaults => {
         format: :json,
       }
  post "/danmaku_sync/:topic_id/:video_index/disable" => "danmaku_sync#disable",
       :defaults => {
         format: :json,
       }
  post "/danmaku_sync/:topic_id/:video_index/run" => "danmaku_sync#run",
       :defaults => {
         format: :json,
       }
  # 站内视频的时长回传（前端 loadedmetadata 时调一次）
  post "/topic/:topic_id/duration" => "topic_meta#update", :defaults => { format: :json }
end

Discourse::Application.routes.draw { mount ::VideoRoom::Engine, at: "video-room" }
