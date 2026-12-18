import Testing
import WebKit
@testable import WebexCore
@testable import WebexFast

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WEBEX_FAST_UI_TESTS"] == "1"))
struct CallMediaPageTests {
    @Test func localPeerReceivesAudioAndVideo() async throws {
        _ = NSApplication.shared
        var ready = 0
        var connected = Set<String>()
        func makePage(_ name: String) -> CallMediaPage {
            CallMediaPage(media: CallMedia()) { _ in ready += 1 } onEvent: { event in
                if event == .connected { connected.insert(name) }
                if event == .failed { Issue.record("WebRTC failed") }
            }
        }
        let caller = makePage("caller")
        let peer = makePage("peer")
        // WebKit suspends audio and canvas capture in a detached view.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = caller.view
        defer { window.contentView = nil }
        defer { caller.close(); peer.close() }
        caller.load()
        peer.load()
        try await wait("Both call pages loaded") { ready == 2 }
        for page in [caller, peer] {
            // Replace the devices before capture. Keep both synthetic tones inaudible.
            let camera = try await page.view.callAsyncJavaScript("""
                element("sound").muted = true;
                const context = new AudioContext();
                const tone = context.createOscillator();
                const output = context.createMediaStreamDestination();
                tone.connect(output);
                tone.start();
                context.resume();
                const canvas = document.createElement("canvas");
                const pen = canvas.getContext("2d");
                const stream = canvas.captureStream(10);
                const timer = setInterval(() => {
                    if (closed) return clearInterval(timer);
                    pen.fillRect(0, 0, canvas.width, canvas.height);
                }, 100);
                Object.defineProperty(navigator, "mediaDevices", {value: {
                    enumerateDevices: async () => [],
                    getUserMedia: async request => request.audio ? output.stream : stream
                }});
                return (await capture(true, false, {})).camera;
                """, in: nil, contentWorld: .page) as? Bool
            try #require(camera == true)
            try await page.connect(relay: nil)
        }

        let offer = try await caller.createOffer(restart: false, relay: nil)
        let answer = try await peer.createAnswer(to: SDP.outgoing(offer))
        try await caller.accept(answer: SDP.incoming(answer))
        try await wait("Both peers connected") { connected.count == 2 }
        try await wait("Audio and video received") {
            try await peer.view.callAsyncJavaScript("""
                const stats = [...(await connection.getStats()).values()].filter(s => s.type === "inbound-rtp");
                return stats.some(s => s.kind === "audio" && s.packetsReceived > 0) &&
                    stats.some(s => s.kind === "video" && s.framesDecoded > 0);
                """, in: nil, contentWorld: .page) as? Bool == true
        }
        await caller.setMuted(true)
        #expect(try await caller.view.evaluateJavaScript("audio.sender.track.enabled") as? Bool == false)
        await caller.setMuted(false)
        #expect(try await caller.view.evaluateJavaScript("audio.sender.track.enabled") as? Bool == true)
        caller.close()
        #expect(try await caller.view.evaluateJavaScript("""
            connection.connectionState === "closed" && [microphone, camera].every(t => t.readyState === "ended")
            """) as? Bool == true)
    }

    @Test func choosingADeviceSwitchesTheSentTrack() async throws {
        _ = NSApplication.shared
        let media = CallMedia()
        var ready = false
        let page = CallMediaPage(media: media) { _ in ready = true } onEvent: { _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = page.view
        defer { window.contentView = nil; page.close() }
        page.load()
        try await wait("Page loaded") { ready }
        // Device IDs are random per page, so the chosen device is found by its label.
        _ = try await page.view.callAsyncJavaScript("""
            const context = new AudioContext();
            const devices = [["audioinput", "Built-in", "a1"], ["audioinput", "Headset", "a2"], ["videoinput", "Camera", "v1"]]
                .map(([kind, label, deviceId]) => ({kind, label, deviceId}));
            window.requests = [];
            Object.defineProperty(navigator, "mediaDevices", {value: {
                enumerateDevices: async () => devices,
                getUserMedia: async request => {
                    const id = request.audio.deviceId?.exact;
                    requests.push(id ?? "default");
                    const track = context.createMediaStreamDestination().stream.getAudioTracks()[0];
                    Object.defineProperty(track, "label", {value: devices.find(d => d.deviceId === id)?.label ?? "Built-in"});
                    return new MediaStream([track]);
                }
            }});
            """, in: nil, contentWorld: .page)
        defer { MediaDevice.Kind.audioinput.chosen = nil }
        MediaDevice.Kind.audioinput.chosen = "Headset"
        #expect(try await page.capture(video: false, muted: false) == false)
        try await page.connect(relay: nil)
        try await wait("Devices listed") { media.devices.count == 3 }
        #expect(media.devices.filter(\.selected).map(\.label) == ["Headset"])

        media.page = page
        media.choose(.audioinput, "Built-in")
        try await wait("Switched") { media.devices.first(where: \.selected)?.label == "Built-in" }
        #expect(MediaDevice.Kind.audioinput.chosen == "Built-in")
        #expect(try await page.view.evaluateJavaScript("""
            requests.join() === "a2,a1" && audio.sender.track === microphone && microphone.label === "Built-in"
            """) as? Bool == true)
    }

    private func wait(_ comment: Comment, until done: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try await !done() {
            try #require(ContinuousClock.now < deadline, comment)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
