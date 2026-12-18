import Foundation

extension AppStore {
    @discardableResult
    public func createMeeting(_ plan: MeetingPlan, joinImmediately: Bool = false) async -> Bool {
        guard !plan.title.isEmpty, plan.start < plan.end, plan.invitees.allSatisfy(\.isEmail),
              !joinImmediately || canStartCall else { return false }
        let session = cache
        if joinImmediately { startingCall = true }
        defer { if joinImmediately && session === cache { startingCall = false } }
        guard let meeting = await perform({ try await $0.createMeeting(plan) }) else { return false }
        meetings.append(meeting)
        meetings.sort { $0.start < $1.start }
        cache.saveMeetings(meetings)
        if joinImmediately, let call = await perform({ try await $0.joinMeeting(meeting, video: true) }) {
            open(call)
        }
        return true
    }

    public func reschedule(_ meeting: Meeting, to plan: MeetingPlan) async -> Bool {
        guard meeting.state == .scheduled, meeting.start > .now, plan.start > .now,
              !plan.title.isEmpty, plan.start < plan.end else { return false }
        var changes = meeting
        changes.title = plan.title
        changes.start = plan.start
        changes.end = plan.end
        guard let updated = await perform({ try await $0.updateMeeting(changes) }),
              let index = meetings.firstIndex(where: { $0.id == meeting.id }) else { return false }
        meetings[index] = updated
        meetings.sort { $0.start < $1.start }
        cache.saveMeetings(meetings)
        return true
    }

    public func deleteMeeting(_ meeting: Meeting) async {
        guard await perform({ try await $0.deleteMeeting(id: meeting.id) }) != nil else { return }
        meetings.removeAll { $0.id == meeting.id }
        cache.saveMeetings(meetings)
    }

    public func startCall(in space: Space, video: Bool) async {
        await start { try await $0.startCall(space: space, video: video) }
    }

    public func joinLink(_ url: URL) {
        guard url.isWebexMeeting, canStartCall else { return }
        open(CallSession(title: "Webex meeting", kind: .meeting, transport: .web(url), isVideoOn: true))
    }

    public func joinMeeting(_ meeting: Meeting, video: Bool) async {
        await start { try await $0.joinMeeting(meeting, video: video) }
    }

    public func joinMeeting(number: String, password: String = "") async {
        guard let digits = number.meetingDigits else { return }
        await start { try await $0.joinMeeting(number: digits, password: password) }
    }

    private func start(_ action: (any WebexBackend) async throws -> CallSession) async {
        guard canStartCall else { return }
        let session = cache
        startingCall = true
        defer {
            if session === cache {
                startingCall = false
                ringWaitingCalls()
            }
        }
        guard let call = await perform(action) else { return }
        open(call)
    }

    /// Answers the ringing call, or ends the current call to answer a waiting one.
    public func acceptIncomingCall(video: Bool) {
        guard !startingCall, var call = incomingCall ?? waitingCall else { return }
        if let url = call.address { waitingCalls[url] = nil }
        if !isFree { endCall() }
        call.isVideoOn = video
        call.kind = video ? .video : .audio
        call.incoming = true
        call.startedAt = .now
        if call.connectedAt != nil { call.connectedAt = .now }
        incomingCall = nil
        open(call)
    }

    public func declineIncomingCall() {
        guard let call = incomingCall ?? waitingCall else { return }
        record(call, as: .declined)
        decline(call)
        incomingCall = nil
        if let url = call.address { waitingCalls[url] = nil }
    }

    func record(_ call: CallSession, as outcome: RecentCall.Direction? = nil) {
        let recent = RecentCall(call, as: outcome)
        recentCalls.removeAll { $0.id == recent.id }
        recentCalls.insert(recent, at: 0)
        cache.record(recent)
        if outcome == .missed { onMissedCall?(call) }
    }

    public func clearCallHistory() {
        recentCalls.removeAll()
        cache.clearCalls()
    }

    public func toggleMute() {
        activeCall?.isMuted.toggle()
        native?.syncMute()
    }

    public func toggleVideo() {
        activeCall?.isVideoOn.toggle()
        native?.syncVideo()
    }

    public func toggleScreenShare() {
        guard activeCall?.phase.isOver != true else { return }
        if let native { native.toggleShare() } else { activeCall?.isScreenSharing.toggle() }
    }

    public func toggleHandRaise() {
        activeCall?.isHandRaised.toggle()
        native?.syncHand()
    }

    public func endCall() {
        if let activeCall, !activeCall.phase.isOver { record(activeCall, as: native?.isUnanswered == true ? .declined : nil) }
        releaseCall()
        activeCall = nil
        isCallMinimized = false
        ringWaitingCalls()
    }
}
