import CoreGraphics
import Foundation

public enum PresenceMode: String, Sendable {
    case automatic, away, keepGreen
}

struct PresenceSchedule {
    enum Update { case read, report }
    let mode: PresenceMode
    private var nextReport = Date.distantPast
    private var nextRead = Date.distantPast

    init(_ mode: PresenceMode) { self.mode = mode }

    mutating func update(at now: Date, idleSeconds: @autoclosure () -> TimeInterval) -> Update? {
        let report = now >= nextReport && (mode == .keepGreen || (mode == .automatic && idleSeconds() < 60))
        guard report || now >= nextRead else { return nil }
        nextRead = now.addingTimeInterval(120)
        if report { nextReport = now.addingTimeInterval(240) }
        return report ? .report : .read
    }
}

extension WebexServices {
    func presence(reportActivity: Bool) async throws -> PresenceStatus {
        let base = try await address(of: "apheleia")
        let device = try await device()
        let headers = ["Cisco-Device-Url": device.url.absoluteString]
        if reportActivity {
            try Task.checkCancellation()
            let user = JSON.string(device.userId)
            try await send("POST", base.appending(path: "events"), body: [
                "subject": user, "label": user, "eventType": "active", "ttl": 600,
            ], headers: headers)
        }
        // The event echoes our request. The composition includes calls, meetings and DND.
        let (state, _) = try await send("GET", base.appending(path: "compositions"),
                                        query: ["userId": device.userId], headers: headers)
        guard let status = state.status.string else { throw URLError(.badServerResponse) }
        return PresenceStatus(webex: status)
    }
}

extension AppStore {
    public func setPresenceMode(_ mode: PresenceMode) {
        cache.mark("presence", id: presenceMode.rawValue, enabled: false)
        if mode != .automatic { cache.mark("presence", id: mode.rawValue, enabled: true) }
        presenceMode = mode
        watchPresence(availableNow: mode != .away)
    }

    func watchPresence(availableNow: Bool = false) {
        presenceTask?.cancel()
        presenceError = nil
        guard let live else {
            me.status = presenceMode == .away ? .away : .active
            return
        }
        presenceTask = Task { [weak self, presenceMode] in
            var schedule = PresenceSchedule(presenceMode)
            var reportNow = availableNow
            while !Task.isCancelled {
                if let self, [.connected, .polling].contains(self.connectionStatus),
                   let update = schedule.update(at: .now, idleSeconds: reportNow ? 0 : Self.idleSeconds) {
                    reportNow = false
                    do {
                        let status = try await live.services.presence(reportActivity: update == .report)
                        guard !Task.isCancelled else { return }
                        self.me.status = status
                        if update == .report || presenceMode == .away { self.presenceError = nil }
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.presenceError = "Couldn’t update availability. \(error.localizedDescription)"
                    }
                }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private static var idleSeconds: TimeInterval {
        let inputs: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]
        return inputs.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
    }
}
