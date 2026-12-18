import Foundation

var loopbackPage: String {
    """
    <!DOCTYPE html>
    <style>
    body { margin: 0; background: #282828; overflow: hidden }
    video { width: 100vw; height: 100vh; object-fit: contain }
    </style>
    <video autoplay muted playsinline></video>
    <script>
    const devices = \(UserDefaults.standard.bool(forKey: "demoDevices"));
    const report = value => window.webkit.messageHandlers.loopback.postMessage(value);
    const sender = new RTCPeerConnection(), receiver = new RTCPeerConnection();
    receiver.ontrack = event => {
      if (event.track.kind === "video") document.querySelector("video").srcObject = new MediaStream([event.track]);
    };
    sender.onicecandidate = event => event.candidate && receiver.addIceCandidate(event.candidate);
    receiver.onicecandidate = event => event.candidate && sender.addIceCandidate(event.candidate);

    const audio = sender.addTransceiver("audio", {direction: "sendonly"}).sender;
    const video = sender.addTransceiver("video", {direction: "sendonly"}).sender;
    let muted = false, videoOn = false, sharing = false, camera, microphone, screen;
    let startingCamera = false, choosingScreen = false;

    function sample() {
      const canvas = document.createElement("canvas");
      canvas.width = 960;
      canvas.height = 540;
      const ctx = canvas.getContext("2d");
      const gradient = ctx.createLinearGradient(0, 0, 960, 540);
      gradient.addColorStop(0, "#06475c");
      gradient.addColorStop(1, "#2c2660");
      const track = canvas.captureStream(2).getVideoTracks()[0];
      function draw() {
        if (track.readyState === "ended") return;
        ctx.fillStyle = gradient;
        ctx.fillRect(0, 0, 960, 540);
        ctx.fillStyle = "white";
        ctx.textAlign = "center";
        ctx.font = "500 40px system-ui";
        ctx.fillText(new Date().toLocaleTimeString(), 480, 265);
        ctx.font = "24px system-ui";
        ctx.fillText("Demo video", 480, 314);
        setTimeout(draw, 500);
      }
      draw();
      return track;
    }

    async function updateCamera() {
      if (!videoOn) {
        camera?.stop();
        camera = null;
      } else if (!camera && !startingCamera) {
        startingCamera = true;
        try {
          camera = devices ? (await navigator.mediaDevices.getUserMedia({video: {width: {ideal: 1280}, height: {ideal: 720}, frameRate: {max: 30}}})).getVideoTracks()[0] : sample();
        } catch {
          report("Camera unavailable · demo video");
          camera = sample();
        }
        startingCamera = false;
        if (!videoOn) return updateCamera();
      }
      if (!screen) await video.replaceTrack(camera ?? null);
    }

    async function updateShare() {
      if (sharing && !screen && !choosingScreen) {
        choosingScreen = true;
        try {
          screen = (await navigator.mediaDevices.getDisplayMedia({video: {width: {max: 1920}, height: {max: 1080}, frameRate: {max: 15}}})).getVideoTracks()[0];
          screen.onended = () => report("stopped");
          if (sharing) report("sharing");
        } catch (error) {
          report(error.name === "NotAllowedError" || error.name === "AbortError" ? "stopped" : "shareFailed");
        }
        choosingScreen = false;
      }
      if (!sharing) {
        screen?.stop();
        screen = null;
      }
      await video.replaceTrack(screen ?? camera ?? null);
    }

    function sync(m, v, s) {
      muted = m;
      if (microphone) microphone.enabled = !m;
      if (v !== videoOn) { videoOn = v; updateCamera().catch(() => report("failed")); }
      if (s !== sharing) { sharing = s; updateShare().catch(() => report("shareFailed")); }
    }

    function sampleAudio() {
      const context = new AudioContext();
      const tone = context.createOscillator();
      const output = context.createMediaStreamDestination();
      tone.connect(output);
      tone.start();
      return output.stream;
    }

    async function connect() {
      await sender.setLocalDescription(await sender.createOffer());
      await receiver.setRemoteDescription(sender.localDescription);
      await receiver.setLocalDescription(await receiver.createAnswer());
      await sender.setRemoteDescription(receiver.localDescription);
      try {
        const stream = devices ? await navigator.mediaDevices.getUserMedia({audio: true}) : sampleAudio();
        microphone = stream.getAudioTracks()[0];
        microphone.enabled = !muted;
        await audio.replaceTrack(microphone);
      } catch { report("Microphone unavailable"); }
    }

    receiver.onconnectionstatechange = () => {
      if (receiver.connectionState === "connected") report("WebRTC connected");
      if (receiver.connectionState === "failed") report("failed");
    };
    window.onpagehide = () => {
      for (const track of [screen, microphone, camera]) track?.stop();
      sender.close();
      receiver.close();
    };
    connect().catch(() => report("failed"));
    </script>
    """
}
