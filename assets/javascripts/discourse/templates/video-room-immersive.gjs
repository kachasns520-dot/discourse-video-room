import bodyClass from "discourse/helpers/body-class";
import hideApplicationFooter from "discourse/helpers/hide-application-footer";
import VideoRoomImmersive from "../components/video-room-immersive.gjs";

export default <template>
  {{bodyClass "video-room-immersive-page"}}
  {{hideApplicationFooter}}
  <VideoRoomImmersive @model={{@model}} />
</template>
