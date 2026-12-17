import Foundation
import Testing
@testable import WebexCore

struct PresenceTests {
    @Test func activityResumesAfterIdleAndIsRateLimited() {
        let start = Date.now
        var schedule = PresenceSchedule(.automatic)
        #expect(schedule.update(at: start, idleSeconds: 900) == .read)
        #expect(schedule.update(at: start + 30, idleSeconds: 1) == .report)
        #expect(schedule.update(at: start + 60, idleSeconds: 5) == nil)
        #expect(schedule.update(at: start + 150, idleSeconds: 0) == .read)
        #expect(schedule.update(at: start + 270, idleSeconds: 0) == .report)
        #expect(schedule.update(at: start + 510, idleSeconds: 200) == .read)
    }

    @Test func keepGreenRenewsWhileIdleAndAwayNeverPublishes() {
        let start = Date.now
        var green = PresenceSchedule(.keepGreen)
        var away = PresenceSchedule(.away)
        for minute in [0, 4, 8, 12] {
            let time = start + Double(minute * 60)
            #expect(green.update(at: time, idleSeconds: 3600) == .report)
            #expect(away.update(at: time, idleSeconds: 0) == .read)
        }
    }

    @MainActor
    @Test func preferencesFollowTheAccountAndDemoStaysLocal() async throws {
        let cache = try CacheStore()
        let store = try AppStore(cache: cache)
        await store.bootstrap(forceDemo: true)
        store.setPresenceMode(.keepGreen)
        #expect(try AppStore(cache: cache).presenceMode == .keepGreen)
        #expect(try AppStore().presenceMode == .automatic)
        store.setPresenceMode(.away)
        await store.syncAll()
        #expect(store.me.status == .away)
        #expect(try AppStore(cache: cache).presenceMode == .away)
        store.setPresenceMode(.automatic)
        #expect(store.me.status == .active)
        #expect(cache.marks("presence").isEmpty)
        #expect(store.presenceTask == nil)
    }
}
