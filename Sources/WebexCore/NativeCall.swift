import Foundation

public enum CallMediaError: LocalizedError, Equatable {
    case microphoneDenied, microphoneMissing, camera, screen, unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            "webex-fast can’t use the microphone. Allow it in System Settings › Privacy & Security › Microphone, then try again."
        case .microphoneMissing: "No working microphone was found. Connect one, then try again."
        case .camera: "The camera is unavailable. Check System Settings › Privacy & Security › Camera."
        case .screen: "Screen sharing is unavailable. Check System Settings › Privacy & Security › Screen & System Audio Recording, then restart webex-fast."
        case .unavailable(let reason): "The call’s audio and video failed: \(reason)"
        }
    }
}

public enum CallMediaEvent: String, Sendable {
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

@MainActor
final class NativeCall {
    private let target: CallTarget
    private let direct: Bool
    private let client: LocusClient
    private let session: () -> CallSession?
    private let update: (_ change: (inout CallSession) -> Void) -> Void
    private let onEnd: (CallPhase, _ page: URL?) -> Void
    private let correlation = UUID().uuidString.lowercased()

    private var engine: (any CallMediaEngine)?
    private var leg: LocusClient.Leg?
    private var locus: Locus?
    private var roap = Roap()
    private var roapError: Error?
    private var relayReply: RoapMessage?
    private var over = false
    private var joining = false
    /// The service may have let us in without us seeing its reply.
    private var joinedUnseen = false
    private(set) var isAnsweredElsewhere = false
    private var mediaReady = false
    private(set) var negotiated = false
    private var restarts = 0
    private var restarting = false
    private var choosingScreen = false
    private var sharing = false
    private var shares = 0
    private var holdsFloor = false
    private(set) var sawOwnShare = false
    private var stopping: Task<Void, Never>?
    private var operations: Task<Void, Never>?

    init(target: CallTarget, direct: Bool, client: LocusClient, session: @escaping () -> CallSession?,
         update: @escaping ((inout CallSession) -> Void) -> Void, onEnd: @escaping (CallPhase, URL?) -> Void) {
        self.target = target
        self.direct = direct
        self.client = client
        self.session = session
        self.update = update
        self.onEnd = onEnd
    }

    private var invitation: URL? { if case .incoming(let url) = target { url } else { nil } }

    var isUnanswered: Bool { invitation != nil && leg == nil && !joining }

    func owns(_ call: URL) -> Bool { call == leg?.call ?? invitation }

    // MARK: Connecting

    func start(_ engine: any CallMediaEngine) {
        guard self.engine == nil, !over else { return }
        self.engine = engine
        // Later media changes queue up behind the connection.
        operations = Task {
            do { try await connect(engine) } catch { fail(error) }
        }
    }

    private func connect(_ engine: any CallMediaEngine) async throws {
        let video = session()?.isVideoOn ?? false
        // Check the microphone before ringing anyone.
        let camera = try await engine.capture(video: video, muted: session()?.isMuted ?? false)
        if video, !camera { update { $0.isVideoOn = false; $0.notice = CallMediaError.camera.errorDescription } }
        guard !over else { return }

        joining = true
        defer { joining = false }
        let device = try await client.device()
        if let invitation {
            // Joining a call that is already over would start a new one.
            let call = try await client.reload(invitation)
            guard call?.keepsRinging == true else {
                joining = false
                return withdraw(call)
            }
        }
        guard !over else { return }
        let reply: LocusClient.Reply
        do {
            reply = try await client.join(target, device: device, correlation: correlation)
        } catch {
            joinedUnseen = error is URLError || (error as? WebexServices.Failure)?.status ?? 0 >= 500
            throw error
        }
        guard let locus = reply.locus, let url = locus.url else { throw URLError(.badServerResponse) }
        leg = LocusClient.Leg(call: url, device: device, correlation: correlation, mediaId: reply.mediaId ?? "")
        joining = false
        guard !over else { return }
        guard locus.isComplete else { throw URLError(.badServerResponse) }
        apply(locus)
        if direct { limitRinging() }

        var answer = reply.roap
        if locus.isInLobby(device: device) {
            try await waitForAdmission(device)
            answer = try await send(.relayRequest)
        }
        guard !over else { return }
        let relay = try await relay(from: answer)
        try await engine.connect(relay: relay)
        try await negotiate()
        negotiated = true
        refreshPhase()
    }

    private func relay(from answer: RoapMessage?) async throws -> CallRelay? {
        if answer == nil { _ = await wait(.seconds(10)) { self.relayReply != nil } }
        guard let answer = answer ?? relayReply, answer.kind == .relayResponse else { return nil }
        if !answer.headers.contains(RoapMessage.noOK) {
            try await send(RoapMessage(.ok, seq: answer.seq))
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
        _ = await wait(.seconds(3600), every: .milliseconds(250)) { self.locus?.isInLobby(device: device) != true }
    }

    private func limitRinging() {
        Task {
            let answered = await wait(.seconds(90), every: .seconds(1)) { ![.calling, .ringing].contains(self.progress) }
            guard !answered, !over, let leg else { return }
            // The answer may have been missed.
            if let latest = try? await client.reload(leg.call) { apply(latest) }
            if [.calling, .ringing].contains(progress) { end(.ended("No answer")) }
        }
    }

    private func wait(_ limit: Duration, every pause: Duration = .milliseconds(50), until done: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !done() {
            guard !over, .now < deadline else { return false }
            try? await Task.sleep(for: pause)
        }
        return true
    }

    // MARK: Negotiation

    @discardableResult
    private func send(_ message: RoapMessage? = nil) async throws -> RoapMessage? {
        guard var current = leg else { throw URLError(.cancelled) }
        current.audioMuted = session()?.isMuted ?? true
        current.videoMuted = session()?.isVideoOn != true
        let reply = try await client.media(current, roap: message)
        if let id = reply.mediaId { leg?.mediaId = id }
        return reply.roap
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
                    if let answer = try await send(message), answer.kind != .relayResponse { await run(roap.receive(answer)) }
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
                // Only a lost offer or answer ends the negotiation.
                if case .send(let message) = action, ![.offer, .offerResponse, .answer].contains(message.kind) { continue }
                roapError = error
                let notify = switch action {
                case .createAnswer, .accept: true
                case .send, .createOffer: false
                }
                await run(roap.abort(notify: notify))
            }
        }
    }

    func receive(_ message: RoapMessage, correlation: String) {
        guard correlation == self.correlation, !over else { return }
        if message.kind == .relayResponse {
            relayReply = message
        } else {
            Task { await run(roap.receive(message)) }
        }
    }

    private func enqueue(_ operation: @escaping () async -> Void) {
        let previous = operations
        operations = Task {
            await previous?.value
            if !over { await operation() }
        }
    }

    // MARK: State

    private var progress: CallPhase {
        guard let locus, let leg else { return .connecting }
        return locus.phase(direct: direct, device: leg.device)
    }

    func apply(_ next: Locus) {
        guard !over else { return }
        guard let leg else {
            if isUnanswered, !next.keepsRinging { withdraw(next) }
            return
        }
        let previous = locus
        locus = next
        let sharedByOthers = next.isSharedByOthers(device: leg.device)
        var people = next.participants
        update { call in
            if let own = people.firstIndex(where: \.isSelf) {
                people[own].isMuted = call.isMuted
                people[own].isVideoOn = call.isVideoOn
                // Marks a share from our other device.
                people[own].isScreenSharing = call.isScreenSharing || people[own].isScreenSharing && sharedByOthers
            }
            call.participants = people
            if next.isHandRaised != previous?.isHandRaised { call.isHandRaised = next.isHandRaised }
        }
        if previous?.isSharedByOthers(device: leg.device) ?? false != sharedByOthers {
            Task { await engine?.showShare(sharedByOthers) }
        }
        if holdsFloor, next.isSharedByMe(device: leg.device) {
            sawOwnShare = true
        } else if sharing, sawOwnShare {
            holdsFloor = false
            update { $0.notice = sharedByOthers ? "Someone else started sharing." : "Your screen share was stopped." }
            stopSharing()
        }
        // Some meetings mute everyone who joins.
        if next.isMutedByHost, previous?.isMutedByHost != true, session()?.isMuted == false {
            update { $0.isMuted = true; $0.notice = "The host muted you." }
            syncMute()
        }
        if case .ended(let reason) = next.phase(direct: direct, device: leg.device) {
            let unanswered = direct && session()?.connectedAt == nil && reason == "Call ended"
            end(.ended(unanswered ? "No answer" : reason))
        } else {
            refreshPhase()
        }
    }

    func callVanished() {
        guard !over, leg != nil || isUnanswered else { return }
        end(.ended("Call ended"))
    }

    private func withdraw(_ call: Locus?) {
        isAnsweredElsewhere = call?.answeredElsewhere == true
        end(.ended(isAnsweredElsewhere ? "Answered or declined on another device" : "Call ended"))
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
            restarts = 0
            refreshPhase()
        case .disconnected:
            mediaReady = false
            refreshPhase()
            guard negotiated else { return }
            // After a network change, the connection can take half a minute to fail on its own.
            Task {
                if await !wait(.seconds(5), every: .milliseconds(250), until: { mediaReady }), !over { reconnect() }
            }
        case .failed:
            mediaReady = false
            refreshPhase()
            reconnect()
        case .shareEnded:
            stopSharing()
        case .cameraLost:
            update { $0.isVideoOn = false; $0.notice = "The camera was disconnected." }
            syncVideo()
        case .microphoneLost:
            update { $0.isMuted = true; $0.notice = "The microphone was disconnected. Unmute to try again." }
            syncMute()
        }
    }

    /// Restarts the connection up to three times until it connects again.
    private func reconnect() {
        guard !restarting else { return }
        guard negotiated, restarts < 3 else { return end(.failed("The connection to the call was lost.")) }
        restarts += 1
        restarting = true
        enqueue { [self] in
            do {
                try await negotiate(restart: true)
                restarting = false
            } catch {
                // The network may still be switching.
                try? await Task.sleep(for: .seconds(3))
                restarting = false
                if !over { reconnect() }
            }
        }
    }

    // MARK: Controls

    func syncMute() {
        guard let muted = session()?.isMuted else { return }
        Task { await engine?.setMuted(muted) }
        enqueue { [self] in
            do {
                try await send()
                if session()?.isMuted == false, locus?.isMutedByHost == true, let leg {
                    try await client.controls(leg, ["audio": ["muted": false]])
                }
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
                        if offer { try await negotiate() } else { try await send() }
                    } catch {
                        update { $0.notice = error.localizedDescription }
                    }
                }
            } catch {
                update { $0.isVideoOn = false; $0.notice = error.localizedDescription }
            }
        }
    }

    func syncHand() {
        guard let raised = session()?.isHandRaised, let leg else { return }
        Task {
            do { try await client.controls(leg, ["hand": ["raised": .bool(raised)]]) } catch {
                guard session()?.isHandRaised == raised else { return }
                update { $0.isHandRaised = !raised; $0.notice = "Couldn’t \(raised ? "raise" : "lower") your hand." }
            }
        }
    }

    func toggleShare() {
        if session()?.isScreenSharing == true { return stopSharing() }
        guard let engine, session()?.phase == .connected, !choosingScreen else { return }
        choosingScreen = true
        Task {
            defer { choosingScreen = false }
            await stopping?.value
            // The call can connect a moment before its first negotiation is complete.
            guard await wait(.seconds(5), until: { negotiated }) else { return }
            do {
                guard try await engine.startSharing(), !over else { return }
                sharing = true
                shares += 1
                update { $0.isScreenSharing = true; $0.notice = nil }
                enqueue { [self, shares] in await offerShare(shares) }
            } catch {
                update { $0.notice = error.localizedDescription }
            }
        }
    }

    private func offerShare(_ share: Int) async {
        guard sharing, share == shares, let leg else { return }
        do {
            try await negotiate()
            if locus?.content == .null {
                await client.refresh(leg.call)
                _ = await wait(.seconds(5)) { self.locus?.content != .null }
            }
            guard sharing, share == shares, !over else { return }
            holdsFloor = true
            try await client.share(leg, granted: true)
        } catch {
            guard share == shares else { return }
            update { $0.notice = "Couldn’t share your screen. \(error.localizedDescription)" }
            stopSharing()
        }
    }

    private func stopSharing() {
        guard sharing else { return }
        sharing = false
        update { $0.isScreenSharing = false }
        // The capture ends now, even if the service has to wait for other changes.
        stopping = Task { await engine?.stopSharing() }
        enqueue { [self] in
            await stopping?.value
            guard let leg else { return }
            let release = holdsFloor && locus?.isSharedByOthers(device: leg.device) != true
            holdsFloor = false
            sawOwnShare = false
            if release {
                do { try await client.share(leg, granted: false) } catch {
                    update { $0.notice = "Others may still see your screen. \(error.localizedDescription)" }
                }
            }
            do { try await negotiate() } catch { update { $0.notice = error.localizedDescription } }
        }
    }

    // MARK: Ending

    private func fail(_ error: Error) {
        guard !over else { return }
        var page: URL?
        // The web fallback also needs a microphone.
        let silent = [.microphoneDenied, .microphoneMissing].contains(error as? CallMediaError)
        if case .meeting(_, let link) = target, !silent { page = link }
        end(.failed(error.localizedDescription), page: page)
    }

    private func end(_ phase: CallPhase, page: URL? = nil) {
        guard !over else { return }
        close()
        onEnd(phase, page)
    }

    /// Stops the media at once. `leave` then tells the service.
    func close() {
        over = true
        engine?.close()
        engine = nil
    }

    func leave(declining: Bool) async {
        while joining { try? await Task.sleep(for: .milliseconds(50)) }
        if let leg {
            await client.leave(leg, as: locus?.me.id.string)
        } else if joinedUnseen {
            await client.abandon(correlation)
        } else if declining, let invitation {
            await client.decline(invitation)
        }
    }
}
