import Darwin
import Foundation
import WebexCore

private func git(_ arguments: String...) -> String? {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/git")
    process.currentDirectoryURL = URL(filePath: #filePath).deletingLastPathComponent()
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    let output = Pipe()
    process.standardOutput = output
    do { try process.run() } catch { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self).trimmed : nil
}

func appVersion() -> String {
    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String { return version }
    if let description = git("describe", "--tags", "--long") {
        return description.replacing(/^v|-g[0-9a-f]+$/, with: "")
    }
    return "0.1-\(git("rev-list", "--count", "HEAD") ?? "0")"
}

private func physicalFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return Double(info.phys_footprint) / (1024 * 1024)
}

private func runBenchmark() throws {
    let clock = ContinuousClock()
    let spaces = (0..<24).map {
        Space(id: "s\($0)", title: "Space \($0)", kind: .group, lastActivity: .now.addingTimeInterval(Double(-$0 * 60)))
    }
    let messages = spaces.flatMap { space in
        (0..<100).map {
            Message(id: "\(space.id)-\($0)", roomId: space.id, personId: "u\($0 % 4)", personName: "User \($0 % 4)",
                    personEmail: "u\($0 % 4)@example.com", text: "Benchmark message \($0) in \(space.title) latency footprint check",
                    created: .now.addingTimeInterval(Double(($0 - 100) * 10)))
        }
    }

    let coldStart = clock.now
    let cache = try CacheStore()
    cache.saveSpaces(spaces)
    cache.saveMessages(messages)
    let loadedSpaces = cache.loadSpaces()
    _ = cache.loadMessages(roomId: loadedSpaces[0].id)
    let coldMs = coldStart.duration(to: clock.now).milliseconds

    var switchDurations: [Double] = []
    switchDurations.reserveCapacity(100)
    for i in 0..<100 {
        let t0 = clock.now
        _ = cache.loadMessages(roomId: loadedSpaces[i % loadedSpaces.count].id)
        switchDurations.append(t0.duration(to: clock.now).milliseconds)
    }
    switchDurations.sort()
    let medianMs = switchDurations[50]
    let p95Ms = switchDurations[95]

    let searchStart = clock.now
    let hits = cache.searchMessages(query: "footprint latency", limit: 50)
    let searchMs = searchStart.duration(to: clock.now).milliseconds

    let memMB = physicalFootprintMB()

    print("""
    webex-fast benchmark (\(spaces.count) spaces, \(messages.count) messages)
      Cold cache seed + load : \(String(format: "%.2f", coldMs)) ms
      Warm switch median     : \(String(format: "%.3f", medianMs)) ms (100 runs)
      Warm switch p95        : \(String(format: "%.3f", p95Ms)) ms (100 runs)
      FTS5 search (\(hits.count) hits)   : \(String(format: "%.3f", searchMs)) ms
      Physical footprint     : \(String(format: "%.1f", memMB)) MB
    """)
}

private extension Duration {
    var milliseconds: Double {
        let c = components
        return Double(c.seconds) * 1000.0 + Double(c.attoseconds) / 1e15
    }
}

if CommandLine.arguments.contains("--version") {
    print(appVersion())
} else if CommandLine.arguments.contains("--benchmark") {
    try runBenchmark()
} else {
    WebexFastApp.main()
}
