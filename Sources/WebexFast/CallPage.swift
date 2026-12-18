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
    .quiet #remote, .minimized video { visibility: hidden }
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
    const picture = {width: {ideal: 1280}, height: {ideal: 720}, frameRate: {max: 30}};
    let connection, audio, video, slides, lastFrame = 0;
    let microphone, camera, screen, muted = false, videoOn = false, closed = false;
    // Labels of the chosen devices by kind. Device IDs change with every page.
    let chosen = {};

    async function find(kind) {
      if (!chosen[kind]) return;
      const devices = await navigator.mediaDevices.enumerateDevices();
      return devices.find(device => device.kind === kind && device.label === chosen[kind])?.deviceId;
    }

    // Opens the chosen device, or the default one if it is missing.
    async function open(kind) {
      const type = kind === "audioinput" ? "audio" : "video";
      const get = async id => {
        const base = type === "audio" ? voice : picture;
        const stream = await navigator.mediaDevices.getUserMedia({[type]: id ? {...base, deviceId: {exact: id}} : base});
        return stream.getTracks()[0];
      };
      const id = await find(kind);
      const track = await (id ? get(id).catch(() => get()) : get());
      if (id || !chosen[kind] || track.label === chosen[kind]) return track;
      // Labels appear only after the first grant.
      const late = await find(kind);
      if (!late) return track;
      track.stop();
      return get(late).catch(() => get());
    }

    async function reportDevices() {
      const using = {audioinput: microphone?.label, videoinput: camera?.label ?? chosen.videoinput,
                     audiooutput: chosen.audiooutput};
      const speakers = !!element("sound").setSinkId;
      const devices = (await navigator.mediaDevices.enumerateDevices())
        .filter(device => device.label && (speakers || device.kind !== "audiooutput"));
      report({devices: devices.map(({kind, label}) => ({kind, label, selected: label === using[kind]}))});
    }

    async function setSpeaker() {
      await element("sound").setSinkId?.(await find("audiooutput") ?? "").catch(() => {});
    }

    function useMicrophone(track) {
      microphone = track;
      track.enabled = !muted;
      track.onended = () => reopen("audioinput");
    }

    function useCamera(track) {
      camera = track ?? null;
      if (camera) camera.onended = () => reopen("videoinput");
      else show("self", false);
      element("self").srcObject = camera && new MediaStream([camera]);
    }
    // Shows the self-view with its first picture rather than as a black box.
    element("self").onresize = () => show("self", !!camera);

    // Switches to the chosen or default device, also when the current one went away.
    async function reopen(kind) {
      const mic = kind === "audioinput";
      if (closed || !mic && !videoOn) return;
      try {
        const track = await open(kind);
        if (closed || !mic && !videoOn) return track.stop();
        const current = mic ? microphone : camera;
        if (current) { current.onended = null; current.stop(); }
        if (mic) useMicrophone(track); else useCamera(track);
        await (mic ? audio : video)?.sender.replaceTrack(track);
      } catch {
        if ((mic ? microphone : camera)?.readyState === "ended") report(mic ? "microphoneLost" : "cameraLost");
      }
    }

    async function choose(kind, label) {
      chosen[kind] = label;
      if (kind === "audiooutput") await setSpeaker(); else await reopen(kind);
      await reportDevices();
    }

    navigator.mediaDevices.ondevicechange = async () => {
      if (closed || !microphone) return;
      const devices = await navigator.mediaDevices.enumerateDevices();
      const present = kind => devices.find(device => device.kind === kind && device.label === chosen[kind]);
      // Follow the system default, which comes first, unless the chosen microphone is there.
      // A microphone that went away reopens on its own.
      const input = present("audioinput") ?? devices.find(device => device.kind === "audioinput");
      if (input && microphone.readyState === "live" && input.deviceId !== microphone.getSettings().deviceId) {
        await reopen("audioinput");
      }
      if (camera && present("videoinput") && camera.label !== chosen.videoinput) await reopen("videoinput");
      await setSpeaker();
      await reportDevices();
    };

    async function capture(withVideo, withMute, labels) {
      chosen = labels;
      muted = withMute;
      videoOn = withVideo;
      const [mic, cam] = await Promise.allSettled([open("audioinput"), withVideo && open("videoinput")]);
      const track = cam.value || null;
      if (closed || mic.status === "rejected") {
        for (const each of [mic.value, track]) each?.stop();
        return closed ? null : {error: mic.reason.name};
      }
      useMicrophone(mic.value);
      // Video may have been switched on and off while the devices opened.
      if (videoOn && !camera && track) useCamera(track); else track?.stop();
      await setSpeaker();
      reportDevices();
      return {camera: !!track};
    }

    const options = relay => ({
      iceServers: relay ? [{urls: relay.urls, username: relay.username, credential: relay.password}] : [],
      bundlePolicy: "max-compat"
    });

    function connect(relay) {
      connection = new RTCPeerConnection(options(relay));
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
      let shown = false;
      const live = visible => {
        shown = visible;
        show("remote", visible);
        report(visible ? "videoStarted" : "videoStopped");
      };
      // Wakes when frames may have stopped instead of polling. Minimized videos present no frames.
      const check = () => {
        if (closed) return;
        const left = lastFrame + 4000 - performance.now();
        if (left > 0 || document.body.classList.contains("minimized")) setTimeout(check, left > 0 ? left : 4000);
        else live(false);
      };
      const arrived = () => {
        lastFrame = performance.now();
        if (shown || closed) return;
        live(true);
        setTimeout(check, 4000);
      };
      const frame = () => { arrived(); remote.requestVideoFrameCallback(frame); };
      remote.requestVideoFrameCallback(frame);
      // Hidden videos present no frames, so decoding starts before the picture is shown.
      remote.onresize = () => { if (remote.videoWidth) arrived(); };
    }

    function minimize(on) {
      show("minimized", on);
      lastFrame = performance.now();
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
      if (relay) connection.setConfiguration(options(relay));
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
      if (!value && microphone?.readyState === "ended") reopen("audioinput");
    }

    async function setVideo(on) {
      videoOn = on;
      if (on && !camera) {
        const track = await open("videoinput");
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
        // Matches the 1080p Webex accepts. Slides need detail, not motion.
        stream = await navigator.mediaDevices.getDisplayMedia({video: {width: {max: 1920}, height: {max: 1080}, frameRate: {max: 15}}});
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
      navigator.mediaDevices.ondevicechange = null;
      for (const track of [microphone, camera, screen]) {
        if (!track) continue;
        track.onended = null;
        track.stop();
      }
      if (connection) connection.onconnectionstatechange = null;
      connection?.close();
      document.body.className = "";
    }
    window.onpagehide = close;
    </script>
    """
