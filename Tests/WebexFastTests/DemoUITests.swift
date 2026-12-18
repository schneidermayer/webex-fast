import AppKit
import Testing

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["WEBEX_FAST_UI_TESTS"] == "1"))
final class DemoUITests {
    private let process = Process()
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

    init() throws {
        try #require(AXIsProcessTrusted(), "The terminal running demo tests needs macOS Accessibility access.")
        let products = Bundle(for: DemoUITests.self).bundleURL.deletingLastPathComponent()
        process.executableURL = products.appending(path: "webex-fast")
        process.arguments = ["--demo"]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        process.environment = ["HOME": directory.path, "TMPDIR": directory.path, "PATH": "/usr/bin:/bin"]
        try process.run()
    }

    deinit {
        if process.isRunning { process.terminate(); process.waitUntilExit() }
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func navigation() async throws {
        try await press("Contacts")
        try await see("Direct messages")
        try await press("Meetings")
        try await see("Upcoming")
        try await press("Back (⌘[)")
        try await see("Direct messages")
    }

    @Test func sendMessage() async throws {
        try await type("Demo message", into: "Write a message to Elena Novak")
        try await press("Send")
        try await see("Demo message")
    }

    @Test func upArrowEditsLastMessage() async throws {
        try await type("Demo message", into: "Write a message to Elena Novak")
        try await press("Send")
        try await see("Demo message")
        key(0x7E)
        try await see("Editing message")
    }

    @Test func tabCompletesMention() async throws {
        try await type("@Ele", into: "Write a message to Elena Novak")
        try await see("Elena Novak")
        key(0x30)
        try await press("Send")
        try await see("@Elena Novak")
    }

    @Test func pastedImageIsAttached() async throws {
        let board = NSPasteboard.general
        // Keep the user's clipboard.
        let saved = (board.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        defer {
            board.clearContents()
            board.writeObjects(saved)
        }
        let pixel = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
                                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        board.clearContents()
        board.setData(pixel.representation(using: .png, properties: [:]), forType: .png)
        _ = try await element("AXTextField", "Write a message to Elena Novak")
        key(0x09, flags: .maskCommand)
        try await see("Image.png")
    }

    @Test func threadReply() async throws {
        try await press("Reply to thread")
        try await type("Demo reply", into: "Write a message to Elena Novak")
        try await press("Send")
        try await see("Demo reply")
        try await press("Collapse thread")
        try await press("3 replies")
        try await see("Demo reply")
    }

    @Test func searchMessages() async throws {
        try await press("Search, meet, and call, ⌘K")
        try await type("street", into: "Search spaces, meetings and messages")
        try await press("I’m at the café across the street. Want to join?")
        try await see("I’m at the café across the street. Want to join?")
        _ = try await element("AXTextField", "Write a message to Lukas Weber")
    }

    @Test func nextUnreadConversation() async throws {
        try await press("Next Unread Conversation", role: "AXMenuItem")
        _ = try await element("AXTextField", "Write a message to Product launch")
    }

    @Test func declineCall() async throws {
        try await press("Simulate Incoming Video Call", role: "AXMenuItem")
        try await see("Elena Novak is calling")
        try await press("Decline")
        try await press("Calling")
        try await see("Declined")
    }

    @Test func callControls() async throws {
        try await press("Simulate Incoming Video Call", role: "AXMenuItem")
        try await press("Answer with audio")
        try await press("Start video")
        _ = try await element("AXButton", "Effects")
        _ = try await element("AXButton", "Share screen")
        try await press("Back to chat")
        try await press("Stop video")
        _ = try await element("AXButton", "Share screen")
    }

    private func key(_ code: CGKeyCode, flags: CGEventFlags = []) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.postToPid(process.processIdentifier)
        }
    }

    private func see(_ value: String) async throws {
        _ = try await element("AXStaticText", value)
    }

    private func press(_ label: String, role: String = "AXButton") async throws {
        let control = try await element(role, label)
        try #require(AXUIElementPerformAction(control, kAXPressAction as CFString) == .success)
    }

    private func type(_ text: String, into placeholder: String) async throws {
        let field = try await element("AXTextField", placeholder)
        try #require(AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success)
    }

    private func element(_ role: String, _ label: String) async throws -> AXUIElement {
        let app = AXUIElementCreateApplication(process.processIdentifier)
        let deadline = ContinuousClock.now + .seconds(5)
        while process.isRunning && .now < deadline {
            for root in app.children where root.role == (role == "AXMenuItem" ? "AXMenuBar" : "AXWindow") {
                if let element = root.find(role, label) { return element }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        struct Missing: Error { let role, label: String }
        throw Missing(role: role, label: label)
    }
}

private extension AXUIElement {
    func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(self, name as CFString, &value)
        return value
    }

    var children: [AXUIElement] { attribute(kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    var role: String? { attribute(kAXRoleAttribute) as? String }

    func find(_ target: String, _ label: String) -> AXUIElement? {
        if role == "AXMenuBarItem", !["Demo", "Navigate"].contains(attribute(kAXTitleAttribute) as? String) { return nil }
        if role == target {
            for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute] {
                if let value = attribute(name) as? String, value.hasSuffix(label) { return self }
            }
        }
        for child in children {
            if let match = child.find(target, label) { return match }
        }
        return nil
    }
}
