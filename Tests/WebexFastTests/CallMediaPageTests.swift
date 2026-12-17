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
            CallMediaPage { _ in ready += 1 } onEvent: { event in
                if event == .connected { connected.insert(name) }
                if event == .failed { Issue.record("WebRTC failed") }
            } onVideo: { _ in }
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
                stream.addTrack(output.stream.getAudioTracks()[0]);
                Object.defineProperty(navigator, "mediaDevices", {value: {getUserMedia: async () => stream}});
                return (await capture(true, false)).camera;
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

    private func wait(_ comment: Comment, until done: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try await !done() {
            try #require(ContinuousClock.now < deadline, comment)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
