import Foundation

extension AppStore {
    func open(_ call: CallSession) {
        activeCall = call
        isCallMinimized = false
        guard case .native(let target) = call.transport, let client = live?.calls else { return }
        let direct = switch target {
        case .person: true
        case .incoming: call.isDirect
        case .space, .meeting: false
        }
        native = NativeCall(target: target, direct: direct, client: client) { [weak self] in
            self?.activeCall.flatMap { $0.id == call.id ? $0 : nil }
        } update: { [weak self] change in
            guard let self, var current = activeCall, current.id == call.id else { return }
            let before = current
            change(&current)
            if current != before { activeCall = current }
        } onEnd: { [weak self] phase, page in
            self?.callEnded(call.id, phase, page: page)
        }
    }

    /// Connects the media page to the call that it was opened for.
    public func attach(_ engine: any CallMediaEngine, to id: String) {
        if activeCall?.id == id { native?.start(engine) }
    }

    public func mediaChanged(_ event: CallMediaEvent, in id: String) {
        if activeCall?.id == id { native?.media(event) }
    }

    private func callEnded(_ id: String, _ phase: CallPhase, page: URL?) {
        guard var call = activeCall, call.id == id else { return }
        native = nil
        if let page {
            call.transport = .web(page)
            call.phase = .connected
            call.connectedAt = .now
            call.participants = []
            activeCall = call
            return
        }
        record(call)
        call.phase = phase
        call.isScreenSharing = false
        activeCall = call
        guard case .ended = phase else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            if activeCall?.id == id { endCall() }
        }
    }

    /// Switches a meeting to Webex’s own page.
    public func useMeetingPage() {
        guard let page = activeCall?.meetingPage else { return }
        releaseCall()
        activeCall?.transport = .web(page)
        activeCall?.phase = .connected
        if activeCall?.connectedAt == nil { activeCall?.connectedAt = .now }
    }

    func releaseCall() {
        guard let call = native else { return }
        native = nil
        call.close()
        Task { [client = live?.calls] in
            await call.leave()
            // Someone may have started calling in the meantime.
            await client?.receive(.connected)
        }
    }

    /// Tells the other side that the call is over before the app quits.
    public func leaveBeforeQuitting() async {
        guard let call = native else { return }
        native = nil
        call.close()
        await call.leave()
    }

    public var needsToLeaveCall: Bool { native != nil }

    // MARK: Incoming

    func observeCalls(of client: LocusClient) -> Task<Void, Never> {
        Task { [weak self] in
            for await update in client.updates {
                guard let self, !Task.isCancelled else { return }
                receive(update, from: client)
            }
        }
    }

    func receive(_ update: CallUpdate, from client: LocusClient) {
        switch update {
        case .roap(let message, let correlation):
            native?.receive(message, correlation: correlation)
        case .gone(let url):
            if let native, native.owns(url) { native.callVanished() }
            if incomingCall?.address == url { stopRinging(missed: true) }
        case .locus(let locus):
            guard let url = locus.url else { return }
            if let native, native.owns(url) {
                native.apply(locus)
            } else if incomingCall?.address == url {
                if !locus.keepsRinging { stopRinging(missed: !locus.answeredElsewhere) }
            } else if locus.startsRinging, canStartCall, !silencedCalls.contains(locus.callKey) {
                silencedCalls.insert(locus.callKey)
                incomingCall = ringing(locus, at: url)
                Task { await client.alert(url) }
            }
        }
    }

    private func ringing(_ locus: Locus, at url: URL) -> CallSession {
        let space = spaces.first { $0.id.webexResourceId == locus.spaceId }
        let direct = space.map { $0.kind == .direct } ?? locus.isOneToOne
        let caller = locus.callerName ?? space?.title ?? "Someone"
        let title = direct ? caller : space?.title ?? locus.json.info.webExMeetingName.string ?? caller
        var call = CallSession(title: title, spaceId: space?.id, kind: direct ? .audio : .meeting,
                               transport: .native(.incoming(url)), participants: locus.participants)
        call.caller = caller
        call.isDirect = direct
        return call
    }

    func stopRinging(missed: Bool) {
        guard let call = incomingCall else { return }
        if missed { record(call, as: .missed) }
        incomingCall = nil
    }

    func ringingChanged() {
        ringTimeout?.cancel()
        ringTimeout = nil
        onRing?(incomingCall)
        guard let call = incomingCall, call.address != nil else { return }
        ringTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled, self?.incomingCall?.id == call.id { self?.stopRinging(missed: true) }
        }
    }

    func decline(_ call: CallSession) {
        guard let url = call.address, let client = live?.calls else { return }
        Task { await client.decline(url) }
    }
}

extension CallSession {
    var address: URL? { if case .native(.incoming(let url)) = transport { url } else { nil } }

    public var webLink: URL? { if case .web(let url) = transport { url } else { nil } }

    public var meetingPage: URL? {
        switch transport {
        case .web(let url), .native(.meeting(_, page: let url?)): url
        default: nil
        }
    }
}
