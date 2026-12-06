import bodyClass from "discourse/helpers/body-class";
import hideApplicationFooter from "discourse/helpers/hide-application-footer";
import VideoRoomShell from "../components/video-room-shell.gjs";

export default <template>
  {{bodyClass "vr-page"}}
  {{hideApplicationFooter}}
  <VideoRoomShell @model={{@model}} />
</template>
