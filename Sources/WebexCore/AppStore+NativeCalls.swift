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
            guard current != before else { return }
            activeCall = current
            if let notice = current.notice, notice != before.notice { expire(notice) }
        } onEnd: { [weak self] phase, page in
            self?.callEnded(call.id, phase, page: page)
        }
    }

    private func expire(_ notice: String) {
        Task {
            try? await Task.sleep(for: .seconds(10))
            if activeCall?.notice == notice { activeCall?.notice = nil }
        }
    }

    public func attach(_ engine: any CallMediaEngine, to id: String) {
        if activeCall?.id == id { native?.start(engine) }
    }

    public func mediaChanged(_ event: CallMediaEvent, in id: String) {
        if activeCall?.id == id { native?.media(event) }
    }

    private func callEnded(_ id: String, _ phase: CallPhase, page: URL?) {
        guard var call = activeCall, call.id == id, let ended = native else { return }
        native = nil
        leave(ended, declining: false)
        call.isScreenSharing = false
        call.isHandRaised = false
        if let page {
            call.transport = .web(page)
            call.phase = .connected
            call.connectedAt = .now
            call.participants = []
            call.notice = nil
            activeCall = call
            return
        }
        if case .failed = phase, ended.isUnanswered, let url = call.address {
            // Allow another attempt while the caller waits.
            hold(call, at: url)
        } else if !ended.isAnsweredElsewhere {
            record(call, as: ended.isUnanswered ? .missed : nil)
        }
        call.phase = phase
        activeCall = call
        ringWaitingCalls()
        guard case .ended = phase else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            if activeCall?.id == id { endCall() }
        }
    }

    public func useMeetingPage() {
        guard var call = activeCall, let page = call.meetingPage else { return }
        releaseCall()
        if call.phase.isOver || call.connectedAt == nil { call.connectedAt = .now }
        call.transport = .web(page)
        call.phase = .connected
        call.notice = nil
        call.isScreenSharing = false
        call.isHandRaised = false
        activeCall = call
    }

    func releaseCall() {
        guard let call = native else { return }
        native = nil
        call.close()
        leave(call, declining: true)
    }

    private func leave(_ call: NativeCall, declining: Bool) {
        finish { await call.leave(declining: declining) }
    }

    private func finish(_ request: @escaping () async -> Void) {
        let id = UUID()
        farewells[id] = Task {
            await request()
            farewells[id] = nil
        }
    }

    public func leaveBeforeQuitting() async {
        releaseCall()
        for farewell in farewells.values { await farewell.value }
    }

    public var needsToLeaveCall: Bool { native != nil || !farewells.isEmpty }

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
            settle(waiting: url, missed: true)
        case .locus(let locus):
            guard let url = locus.url else { return }
            if let native, native.owns(url) {
                native.apply(locus)
            } else if incomingCall?.address == url {
                if !locus.keepsRinging { stopRinging(missed: !locus.answeredElsewhere) }
            } else if waitingCalls[url] != nil {
                if !locus.keepsRinging {
                    settle(waiting: url, missed: !locus.answeredElsewhere)
                } else if canStartCall {
                    waitingCalls[url] = nil
                    incomingCall = ringing(locus, at: url)
                }
            } else if locus.startsRinging, !silencedCalls.contains(locus.callKey) {
                silencedCalls.insert(locus.callKey)
                let call = ringing(locus, at: url)
                if canStartCall { incomingCall = call } else { hold(call, at: url) }
                Task { await client.alert(url) }
            }
        }
    }

    /// The first caller waiting for the current call to end.
    public var waitingCall: CallSession? {
        isFree ? nil : waitingCalls.values.min { $0.startedAt < $1.startedAt }
    }

    private func hold(_ call: CallSession, at url: URL) {
        waitingCalls[url] = call
        Task {
            try? await Task.sleep(for: .seconds(60))
            if waitingCalls[url]?.id == call.id { settle(waiting: url, missed: true) }
        }
    }

    private func settle(waiting url: URL, missed: Bool) {
        guard let call = waitingCalls.removeValue(forKey: url), missed else { return }
        record(call, as: .missed)
    }

    func ringWaitingCalls() {
        guard canStartCall, let client = live?.calls else { return }
        for url in waitingCalls.keys { Task { await client.refresh(url) } }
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
        guard let call = incomingCall else { return ringWaitingCalls() }
        guard call.address != nil else { return }
        ringTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled, self?.incomingCall?.id == call.id { self?.stopRinging(missed: true) }
        }
    }

    func decline(_ call: CallSession) {
        guard let url = call.address, let client = live?.calls else { return }
        finish { await client.decline(url) }
    }
}

extension CallSession {
    var address: URL? { if case .native(.incoming(let url)) = transport { url } else { nil } }

    public var webLink: URL? { if case .web(let url) = transport { url } else { nil } }

    /// Hands are raised in meetings, not in calls between two people.
    public var canRaiseHand: Bool { transport == .demo || webLink == nil && participants.count > 2 && phase == .connected }

    public var canUseMeetingPage: Bool {
        if case .ended = phase { return false }
        return meetingPage != nil
    }

    var meetingPage: URL? {
        switch transport {
        case .web(let url), .native(.meeting(_, page: let url?)): url
        default: nil
        }
    }
}
