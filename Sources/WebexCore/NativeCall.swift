import Foundation

public enum CallMediaError: LocalizedError, Equatable {
    case microphoneDenied, microphoneMissing, camera, screen, unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            "webex-lite can’t use the microphone. Allow it in System Settings › Privacy & Security › Microphone, then call again."
        case .microphoneMissing: "No working microphone was found. Connect one, then call again."
        case .camera: "The camera is unavailable. Check System Settings › Privacy & Security › Camera."
        case .screen: "Screen sharing is unavailable. Check System Settings › Privacy & Security › Screen & System Audio Recording."
        case .unavailable(let reason): "The call’s audio and video failed: \(reason)"
        }
    }
}

public enum CallMediaEvent: Equatable, Sendable {
    case connected, disconnected, failed, shareEnded, cameraLost, microphoneLost
}

/// Captures, sends and plays media. The app implements it with WebRTC in a local page.
@MainActor
public protocol CallMediaEngine: AnyObject {
    /// Opens the microphone, and the camera if wanted. Returns whether the camera works.
    func capture(video: Bool, muted: Bool) async throws -> Bool
    func connect(relay: CallRelay?) async throws
    func createOffer(restart: Bool, relay: CallRelay?) async throws -> String
    func createAnswer(to offer: String) async throws -> String
    func accept(answer: String) async throws
    func setMuted(_ muted: Bool) async
    /// Returns whether the change needs a new offer.
    func setVideo(_ on: Bool) async throws -> Bool
    /// Returns `false` if the person cancelled the picker.
    func startSharing() async throws -> Bool
    func stopSharing() async
    func showShare(_ visible: Bool) async
    func close()
}

/// One call from invitation to hang-up.
@MainActor
final class NativeCall {
    private let target: CallTarget
    private let direct: Bool
    private let client: LocusClient
    private let session: () -> CallSession?
    private let update: (_ change: (inout CallSession) -> Void) -> Void
    private let onEnd: (CallPhase, _ page: URL?) -> Void

    private var engine: (any CallMediaEngine)?
    private var device: URL?
    private var leg: LocusClient.Leg
    private var locus: Locus?
    private var roap = Roap()
    private var roapError: Error?
    private var relayReply: RoapMessage?
    private var over = false
    private var joining = false
    private var mediaReady = false
    private var negotiated = false
    private var restarted = false
    private var choosingScreen = false
    private var sharing = false
    private var sawOwnShare = false
    private var operations: Task<Void, Never>?

    init(target: CallTarget, direct: Bool, client: LocusClient, session: @escaping () -> CallSession?,
         update: @escaping ((inout CallSession) -> Void) -> Void, onEnd: @escaping (CallPhase, URL?) -> Void) {
        self.target = target
        self.direct = direct
        self.client = client
        self.session = session
        self.update = update
        self.onEnd = onEnd
        let call: URL? = if case .incoming(let url) = target { url } else { nil }
        leg = LocusClient.Leg(call: call ?? URL(filePath: "/"), correlation: UUID().uuidString.lowercased())
    }

    func owns(_ call: URL?) -> Bool { call == leg.call }

    // MARK: Connecting

    func start(_ engine: any CallMediaEngine) {
        guard self.engine == nil, !over else { return }
        self.engine = engine
        // Later media changes queue up behind the connection.
        operations = Task {
            do { try await connect(engine) } catch { await fail(error) }
        }
    }

    private func connect(_ engine: any CallMediaEngine) async throws {
        let video = session()?.isVideoOn ?? false
        // The microphone comes first: nobody should be rung by a call that can’t carry a voice.
        let camera = try await engine.capture(video: video, muted: session()?.isMuted ?? false)
        if video, !camera { update { $0.isVideoOn = false; $0.notice = CallMediaError.camera.errorDescription } }
        guard !over else { return }

        let device = try await client.device()
        self.device = device
        joining = true
        defer { joining = false }
        let reply = try await client.join(target, correlation: leg.correlation)
        guard let locus = reply.locus, let url = locus.url else { throw URLError(.badServerResponse) }
        leg = LocusClient.Leg(call: url, correlation: leg.correlation, mediaId: reply.mediaId ?? "")
        self.locus = locus
        joining = false
        guard !over else { return }
        apply(locus)
        if direct { limitRinging() }

        var answer = reply.roap
        if locus.isInLobby(device: device) {
            try await waitForAdmission(device)
            answer = try await client.media(currentLeg, roap: .relayRequest).roap
        }
        guard !over else { return }
        let relay = try await relay(from: answer)
        try await engine.connect(relay: relay)
        try await negotiate()
        negotiated = true
        refreshPhase()
    }

    private func relay(from answer: RoapMessage?) async throws -> CallRelay? {
        var answer = answer ?? relayReply
        if answer == nil, await wait(.seconds(10), until: { self.relayReply != nil }) { answer = relayReply }
        guard let answer, answer.kind == .relayResponse else { return nil }
        if !answer.headers.contains(RoapMessage.noOK) {
            _ = try await client.media(currentLeg, roap: RoapMessage(.ok, seq: answer.seq))
        }
        return answer.relay
    }

    private func waitForAdmission(_ device: URL) async throws {
        let own = locus?.me.devices.array.first { $0["url"].url == device }
        let keepAlive = Task {
            guard let own, let url = own.keepAliveUrl.url, let seconds = own.keepAliveSecs.int, seconds > 1 else { return }
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds((seconds - 1) * 750))
                try await client.keepAlive(url)
            }
        }
        defer { keepAlive.cancel() }
        _ = await wait(.seconds(3600)) { self.locus?.isInLobby(device: device) != true }
    }

    private func limitRinging() {
        Task {
            let answered = await wait(.seconds(90)) { ![.calling, .ringing].contains(self.progress) }
            if !answered, !over { await end(.ended("No answer")) }
        }
    }

    private func wait(_ limit: Duration, until done: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !done() {
            guard !over, .now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    // MARK: Negotiation

    private var currentLeg: LocusClient.Leg {
        var leg = leg
        leg.audioMuted = session()?.isMuted ?? true
        leg.videoMuted = session()?.isVideoOn != true
        return leg
    }

    private func negotiate(restart: Bool = false) async throws {
        roapError = nil
        await run(roap.negotiate(restart: restart))
        let settled = await wait(.seconds(20)) { self.roap.settled }
        guard !over else { return }
        if !settled { await run(roap.abort()) }
        if roap.failed || !settled { throw roapError ?? CallMediaError.unavailable("Webex didn’t answer.") }
    }

    private func run(_ actions: [Roap.Action]) async {
        guard let engine else { return }
        for action in actions where !over {
            do {
                switch action {
                case .send(let message):
                    let reply = try await client.media(currentLeg, roap: message)
                    if let id = reply.mediaId { leg.mediaId = id }
                    if let answer = reply.roap, answer.kind != .relayResponse { await run(roap.receive(answer)) }
                case .createOffer(let restart, let relay):
                    let sdp = try await SDP.outgoing(engine.createOffer(restart: restart, relay: relay))
                    await run(roap.offered(sdp))
                case .createAnswer(let offer):
                    let sdp = try await SDP.outgoing(engine.createAnswer(to: SDP.incoming(offer)))
                    await run(roap.answered(sdp))
                case .accept(let answer):
                    try await engine.accept(answer: SDP.incoming(answer))
                    await run(roap.accepted())
                }
            } catch {
                if case .send(let message) = action {
                    // Only a lost offer or answer ends the negotiation.
                    guard [.offer, .offerResponse, .answer].contains(message.kind) else { continue }
                    roapError = error
                    await run(roap.abort())
                } else {
                    roapError = error
                    if case .createOffer = action { await run(roap.abort()) } else { await run(roap.abort(notify: true)) }
                }
            }
        }
    }

    func receive(_ message: RoapMessage, correlation: String) {
        guard correlation == leg.correlation, !over else { return }
        if message.kind == .relayResponse {
            relayReply = message
        } else {
            Task { await run(roap.receive(message)) }
        }
    }

    /// Runs media changes one after another.
    private func enqueue(_ operation: @escaping () async -> Void) {
        let previous = operations
        operations = Task {
            await previous?.value
            if !over { await operation() }
        }
    }

    // MARK: State

    private var progress: CallPhase {
        guard let locus, let device else { return .connecting }
        return locus.phase(direct: direct, device: device)
    }

    func apply(_ next: Locus) {
        guard !over, let device else { return }
        let previous = locus
        locus = next
        var people = next.participants
        update { call in
            if let own = people.firstIndex(where: \.isSelf) {
                people[own].isMuted = call.isMuted
                people[own].isVideoOn = call.isVideoOn
                people[own].isScreenSharing = call.isScreenSharing
            }
            call.participants = people
        }
        if previous?.isSharedByOthers != next.isSharedByOthers {
            let visible = next.isSharedByOthers
            Task { await engine?.showShare(visible) }
        }
        if next.isSharedByMe { sawOwnShare = true }
        if sharing, sawOwnShare, next.isSharedByOthers {
            update { $0.notice = "Someone else started sharing." }
            stopSharing()
        }
        if next.isMutedByHost, previous?.isMutedByHost == false, session()?.isMuted == false {
            update { $0.isMuted = true; $0.notice = "The host muted you." }
            syncMute()
        }
        if case .ended(let reason) = next.phase(direct: direct, device: device) {
            let unanswered = direct && session()?.connectedAt == nil && reason == "Call ended"
            Task { await end(.ended(unanswered ? "No answer" : reason)) }
        } else {
            refreshPhase()
        }
    }

    func callVanished() {
        guard !over, locus != nil else { return }
        Task { await end(.ended("Call ended")) }
    }

    private func refreshPhase() {
        guard !over else { return }
        var phase = progress
        if phase == .connected, !mediaReady {
            phase = session()?.connectedAt == nil ? .connecting : .reconnecting
        }
        update { call in
            if phase == .connected, call.connectedAt == nil { call.connectedAt = .now }
            call.phase = phase
        }
    }

    func media(_ event: CallMediaEvent) {
        guard !over else { return }
        switch event {
        case .connected:
            mediaReady = true
            restarted = false
            refreshPhase()
        case .disconnected:
            mediaReady = false
            refreshPhase()
        case .failed:
            mediaReady = false
            refreshPhase()
            reconnect()
        case .shareEnded:
            stopSharing()
        case .cameraLost:
            update { $0.isVideoOn = false; $0.notice = CallMediaError.camera.errorDescription }
            syncVideo()
        case .microphoneLost:
            update { $0.notice = "The microphone was disconnected. Others can’t hear you." }
        }
    }

    private func reconnect() {
        guard !restarted, negotiated else {
            Task { await end(.failed("The connection to the call was lost.")) }
            return
        }
        restarted = true
        enqueue { [self] in
            for attempt in 1...3 {
                do { return try await negotiate(restart: true) } catch where attempt < 3 && !over {
                    try? await Task.sleep(for: .seconds(3))
                } catch { await end(.failed("The connection to the call was lost.")) }
            }
        }
    }

    // MARK: Controls

    func syncMute() {
        guard let muted = session()?.isMuted else { return }
        Task { await engine?.setMuted(muted) }
        enqueue { [self] in
            do {
                _ = try await client.media(currentLeg)
                if session()?.isMuted == false, locus?.isMutedByHost == true { try await client.liftHostMute(leg) }
            } catch {
                guard !over, session()?.isMuted == false, locus?.isMutedByHost == true else { return }
                update { $0.isMuted = true; $0.notice = "The host doesn’t allow you to unmute." }
                await engine?.setMuted(true)
            }
        }
    }

    func syncVideo() {
        guard let on = session()?.isVideoOn, let engine else { return }
        Task {
            do {
                let offer = try await engine.setVideo(on)
                enqueue { [self] in
                    do {
                        if offer { try await negotiate() } else { _ = try await client.media(currentLeg) }
                    } catch {
                        update { $0.notice = error.localizedDescription }
                    }
                }
            } catch {
                update { $0.isVideoOn = false; $0.notice = error.localizedDescription }
            }
        }
    }

    func toggleShare() {
        if session()?.isScreenSharing == true { return stopSharing() }
        guard let engine, negotiated, !choosingScreen else { return }
        choosingScreen = true
        Task {
            defer { choosingScreen = false }
            do {
                guard try await engine.startSharing(), !over else { return }
                sharing = true
                sawOwnShare = false
                update { $0.isScreenSharing = true; $0.notice = nil }
                enqueue { [self] in await offerShare() }
            } catch {
                update { $0.notice = error.localizedDescription }
            }
        }
    }

    private func offerShare() async {
        guard sharing else { return }
        do {
            try await negotiate()
            if locus?.content == .null {
                await client.refresh(leg.call)
                _ = await wait(.seconds(5)) { self.locus?.content != .null }
            }
            guard sharing, !over else { return }
            try await client.share(leg, granted: true)
        } catch {
            update { $0.notice = "Couldn’t share your screen. \(error.localizedDescription)" }
            stopSharing()
        }
    }

    private func stopSharing() {
        guard sharing else { return }
        sharing = false
        update { $0.isScreenSharing = false }
        enqueue { [self] in
            await engine?.stopSharing()
            if locus?.isSharedByOthers != true { try? await client.share(leg, granted: false) }
            do { try await negotiate() } catch { update { $0.notice = error.localizedDescription } }
        }
    }

    // MARK: Ending

    private func fail(_ error: Error) async {
        guard !over else { return }
        var page: URL?
        if case .meeting(_, let link) = target, !(error is CallMediaError) { page = link }
        await end(.failed(error.localizedDescription), page: page)
    }

    private func end(_ phase: CallPhase, page: URL? = nil) async {
        guard !over else { return }
        close()
        onEnd(phase, page)
        await leave()
    }

    /// Stops the media at once. `leave` then tells the service.
    func close() {
        over = true
        engine?.close()
        engine = nil
    }

    func leave() async {
        while joining { try? await Task.sleep(for: .milliseconds(50)) }
        guard let id = locus?.me.id.string else { return }
        await client.leave(leg, as: id)
    }
}
