/// Captures, sends and plays the media of one call. Swift does all the signalling.
let callPage = """
    <!DOCTYPE html>
    <style>
    html, body { margin: 0; height: 100%; background: #282828; overflow: hidden }
    video { position: absolute; display: none; object-fit: contain }
    .remote #remote, .share #share { display: block; inset: 0; width: 100%; height: 100% }
    .share.remote #remote, .self #self {
      display: block; inset: auto; right: 12px; width: 22%; max-width: 260px; height: auto;
      border-radius: 10px; background: #161616; box-shadow: 0 2px 12px #0008
    }
    .share.remote #remote { top: 12px; z-index: 1 }
    .quiet #remote { visibility: hidden }
    .self #self { bottom: 12px; z-index: 2; transform: scaleX(-1) }
    </style>
    <body>
    <audio id="sound" autoplay></audio>
    <video id="remote" autoplay muted playsinline></video>
    <video id="share" autoplay muted playsinline></video>
    <video id="self" autoplay muted playsinline></video>
    <script>
    const element = id => document.getElementById(id);
    const show = (name, visible) => document.body.classList.toggle(name, visible);
    const report = event => window.webkit.messageHandlers.call.postMessage(event);
    const voice = {echoCancellation: true, noiseSuppression: true, autoGainControl: true};
    const picture = {width: {ideal: 1280}, height: {ideal: 720}};
    let connection, audio, video, slides;
    let microphone, camera, screen, muted = false, videoOn = false, closed = false;

    function useMicrophone(track) {
      microphone = track;
      track.enabled = !muted;
      track.onended = reopenMicrophone;
    }

    async function reopenMicrophone() {
      if (closed) return;
      try {
        const stream = await navigator.mediaDevices.getUserMedia({audio: voice});
        if (closed) return stream.getTracks().forEach(track => track.stop());
        useMicrophone(stream.getAudioTracks()[0]);
        await audio?.sender.replaceTrack(microphone);
      } catch { report("microphoneLost"); }
    }

    function useCamera(track) {
      camera = track ?? null;
      if (camera) camera.onended = () => { useCamera(null); report("cameraLost"); };
      element("self").srcObject = camera && new MediaStream([camera]);
      show("self", !!camera);
    }

    async function capture(withVideo, withMute) {
      muted = withMute;
      videoOn = withVideo;
      let stream;
      try {
        stream = await navigator.mediaDevices.getUserMedia({audio: voice, video: withVideo && picture});
      } catch (error) {
        if (!withVideo) return {error: error.name};
        try { stream = await navigator.mediaDevices.getUserMedia({audio: voice}); }
        catch (error) { return {error: error.name}; }
      }
      if (closed) return stream.getTracks().forEach(track => track.stop());
      useMicrophone(stream.getAudioTracks()[0]);
      const [track] = stream.getVideoTracks();
      if (videoOn) useCamera(track); else track?.stop();
      return {camera: !!track};
    }

    const servers = relay => relay ? [{urls: relay.urls, username: relay.username, credential: relay.password}] : [];

    function connect(relay) {
      const options = {iceServers: servers(relay), bundlePolicy: "max-compat"};
      connection = new RTCPeerConnection(options);
      audio = connection.addTransceiver(microphone, {direction: "sendrecv"});
      video = connection.addTransceiver(camera ?? "video", {direction: camera ? "sendrecv" : "recvonly"});
      slides = connection.addTransceiver("video", {direction: "recvonly"});
      for (const [id, transceiver] of [["sound", audio], ["remote", video], ["share", slides]]) {
        element(id).srcObject = new MediaStream([transceiver.receiver.track]);
      }
      watchFrames();
      connection.onconnectionstatechange = () => report(connection.connectionState);
    }

    // The far end keeps its track when its camera is off, so only arriving frames tell.
    function watchFrames() {
      const remote = element("remote");
      let last = -Infinity, shown = false;
      const arrived = () => {
        last = performance.now();
        remote.requestVideoFrameCallback(arrived);
      };
      remote.requestVideoFrameCallback(arrived);
      const timer = setInterval(() => {
        if (closed) return clearInterval(timer);
        const live = performance.now() - last < 4000;
        if (live === shown) return;
        shown = live;
        show("remote", live);
        report(live ? "videoStarted" : "videoStopped");
      }, 250);
      // Hidden videos present no frames, so decoding starts before the picture is shown.
      remote.onresize = () => { if (remote.videoWidth) last = performance.now(); };
    }

    // Right after a restart the state still reads "complete", but the candidates are gone.
    async function gathered() {
      const media = () => connection.localDescription.sdp.split("\\nm=").slice(1);
      const ready = () => connection.iceGatheringState === "complete" && media().every(part => part.includes("a=candidate:"));
      const limit = performance.now() + 3000;
      while (!ready() && performance.now() < limit) await new Promise(resolve => setTimeout(resolve, 50));
    }

    async function settle() {
      if (connection.signalingState === "have-local-offer") await connection.setLocalDescription({type: "rollback"});
    }

    async function createOffer(restart, relay) {
      await settle();
      if (relay) connection.setConfiguration({iceServers: servers(relay), bundlePolicy: "max-compat"});
      await connection.setLocalDescription(await connection.createOffer({iceRestart: restart}));
      await gathered();
      return connection.localDescription.sdp;
    }

    async function createAnswer(sdp) {
      await settle();
      await connection.setRemoteDescription({type: "offer", sdp});
      await connection.setLocalDescription(await connection.createAnswer());
      await gathered();
      return connection.localDescription.sdp;
    }

    async function accept(sdp) {
      await connection.setRemoteDescription({type: "answer", sdp});
      // A restart that keeps the connection alive reports no change.
      if (connection.connectionState === "connected") report("connected");
    }

    function setMuted(value) {
      muted = value;
      if (microphone) microphone.enabled = !value;
      if (!value && microphone?.readyState === "ended") reopenMicrophone();
    }

    async function setVideo(on) {
      videoOn = on;
      if (on && !camera) {
        const stream = await navigator.mediaDevices.getUserMedia({video: picture});
        const [track] = stream.getVideoTracks();
        if (closed || !videoOn || camera) track.stop(); else useCamera(track);
      } else if (!on && camera) {
        camera.onended = null;
        camera.stop();
        useCamera(null);
      }
      if (!connection || closed) return false;
      await video.sender.replaceTrack(camera);
      if (!camera) return false;
      video.direction = "sendrecv";
      // An earlier offer may have failed, so only what was negotiated counts.
      return !["sendrecv", "sendonly"].includes(video.currentDirection);
    }

    async function startSharing() {
      const started = performance.now();
      let stream;
      try {
        stream = await navigator.mediaDevices.getDisplayMedia({video: true});
      } catch (error) {
        const refused = error.name === "NotAllowedError" || error.name === "AbortError";
        // Nobody cancels a picker this fast: macOS refused to show it.
        return refused && performance.now() - started > 400 ? "cancelled" : "failed";
      }
      const [track] = stream.getVideoTracks();
      if (closed || !connection) { track.stop(); return "cancelled"; }
      await stopSharing();
      screen = track;
      screen.contentHint = "detail";
      screen.onended = () => report("shareEnded");
      await slides.sender.replaceTrack(screen);
      slides.direction = "sendrecv";
      return "started";
    }

    async function stopSharing() {
      if (!screen) return;
      screen.onended = null;
      screen.stop();
      screen = null;
      await slides.sender.replaceTrack(null);
      slides.direction = "recvonly";
    }

    function close() {
      closed = true;
      for (const track of [microphone, camera, screen]) {
        if (!track) continue;
        track.onended = null;
        track.stop();
      }
      if (connection) connection.onconnectionstatechange = null;
      connection?.close();
      show("self", false);
      show("remote", false);
      show("share", false);
    }
    window.onpagehide = close;
    </script>
    """
