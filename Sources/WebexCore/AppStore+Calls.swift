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
            activeCall = call
            isCallMinimized = false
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
        activeCall = CallSession(title: "Webex meeting", kind: .meeting, webLink: url, isVideoOn: true)
        isCallMinimized = false
    }

    public func joinMeeting(_ meeting: Meeting, video: Bool) async {
        await start { try await $0.joinMeeting(meeting, video: video) }
    }

    public func joinMeeting(number: String, password: String = "") async {
        let digits = number.filter { !$0.isWhitespace && $0 != "-" }
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return }
        await start { try await $0.joinMeeting(number: digits, password: password) }
    }

    private func start(_ action: (any WebexBackend) async throws -> CallSession) async {
        guard canStartCall else { return }
        let session = cache
        startingCall = true
        defer { if session === cache { startingCall = false } }
        guard let call = await perform(action) else { return }
        activeCall = call
        isCallMinimized = false
    }

    public func acceptIncomingCall(video: Bool) {
        guard activeCall == nil, !startingCall, var call = incomingCall else { return }
        call.isVideoOn = video
        call.kind = video ? .video : .audio
        call.incoming = true
        call.startedAt = .now
        incomingCall = nil
        activeCall = call
        isCallMinimized = false
    }

    public func declineIncomingCall() {
        if let incomingCall { record(incomingCall, declined: true) }
        incomingCall = nil
    }

    private func record(_ call: CallSession, declined: Bool = false) {
        let recent = RecentCall(call, declined: declined)
        recentCalls.insert(recent, at: 0)
        cache.record(recent)
    }

    public func clearCallHistory() {
        recentCalls.removeAll()
        cache.clearCalls()
    }

    public func toggleMute() {
        activeCall?.isMuted.toggle()
    }

    public func toggleVideo() {
        activeCall?.isVideoOn.toggle()
    }

    public func toggleScreenShare() {
        activeCall?.isScreenSharing.toggle()
    }

    public func toggleHandRaise() {
        activeCall?.isHandRaised.toggle()
    }

    public func endCall() {
        if let activeCall { record(activeCall) }
        activeCall = nil
        isCallMinimized = false
    }
}
