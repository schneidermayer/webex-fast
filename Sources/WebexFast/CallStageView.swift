import AVFoundation
import SwiftUI
import WebKit
import WebexCore

struct CallMiniBar: View {
    let store: AppStore
    let call: CallSession

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(call.phase == .connected ? Color.webexGreen : .orange).frame(width: 8, height: 8)
            Text(call.title).fontWeight(.semibold).lineLimit(1)
            CallStatus(call: call)
            if let notice = call.notice { Text(notice).lineLimit(1).foregroundStyle(.orange) }
            Spacer()
            DeviceButtons(store: store, call: call)
                .labelStyle(.iconOnly)
            IconButton("Expand call", "arrow.up.left.and.arrow.down.right") { store.isCallMinimized = false }
            IconButton("Leave call", "phone.down.fill", tint: .red, action: store.endCall)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(.green.opacity(0.12))
    }
}

struct CallStatus: View {
    let call: CallSession

    var body: some View {
        if call.phase == .connected, let start = call.connectedAt {
            Text(start, style: .timer).monospacedDigit().foregroundStyle(.secondary)
        } else {
            Text(call.phase.label).lineLimit(1).foregroundStyle(.secondary)
        }
    }
}

struct CallAvatar: View {
    let store: AppStore
    let call: CallSession
    var name: String?
    var size: CGFloat = 30

    var body: some View {
        if let space = store.spaces.first(where: { $0.id == call.spaceId }) {
            SpaceAvatar(store: store, space: space, size: size)
        } else {
            Avatar(name: name ?? call.title, size: size)
        }
    }
}

struct CallStageView: View {
    let store: AppStore
    let call: CallSession
    @Environment(CallMedia.self) private var media
    @State private var showsPeople = false
    @State private var indicator = SharingIndicator()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(call.title).font(.headline).lineLimit(1)
                CallStatus(call: call)
                Spacer()
                if let url = call.webLink {
                    Link("Open in browser", destination: url)
                } else if call.canUseMeetingPage {
                    Button("Use meeting page", action: store.useMeetingPage).buttonStyle(.link)
                }
                Button("Back to chat", systemImage: "chevron.down") { store.isCallMinimized = true }
                    .buttonStyle(PillStyle(selected: true))
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            if let error = call.notice ?? media.error {
                HStack {
                    Text(error).foregroundStyle(.orange).textSelection(.enabled)
                    if let url = CallMediaError.settings(for: error) { Link("Open System Settings", destination: url) }
                }
                .font(.callout).padding(.horizontal, 14).padding(.bottom, 8)
            }
            switch call.transport {
            case .demo: demoStage
            case .native: nativeStage
            case .web: CallWebView(store: store, call: call, media: media)
            }
            controls
        }
        .foregroundStyle(.white)
        .background(Color(white: 0.095))
        .environment(\.colorScheme, .dark)
        .onChange(of: call.isScreenSharing, initial: true) { _, sharing in
            if sharing { indicator.show(store) } else { indicator.hide() }
        }
        .onDisappear { indicator.hide() }
    }

    private var nativeStage: some View {
        let others = call.participants.filter { !$0.isSelf }
        // Our own entry shares only from another of our devices.
        let sharer = call.isScreenSharing ? nil : call.participants.first(where: \.isScreenSharing)
        let quiet = !others.contains(where: \.isVideoOn)
        let name = others.count == 1 ? others[0].name : call.title
        return VStack(spacing: 8) {
            ZStack {
                NativeCallView(store: store, id: call.id, media: media, quiet: quiet, minimized: store.isCallMinimized)
                if call.phase.isOver {
                    endedMessage
                } else if !media.remoteVideo || quiet, sharer == nil {
                    VStack(spacing: 14) {
                        CallAvatar(store: store, call: call, name: name, size: 92)
                        Text(name).font(.title2.weight(.medium))
                        if call.phase != .connected {
                            Text(call.phase.label).foregroundStyle(.secondary)
                        } else if others.isEmpty {
                            Text("Waiting for others to join").foregroundStyle(.secondary)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.16))
            .overlay(alignment: .bottomLeading) {
                if !call.phase.isOver {
                    HStack(spacing: 6) {
                        if let text = sharer.map({ $0.isSelf ? "Shared from your other device" : "\($0.name) is sharing" }) ?? (call.isScreenSharing ? "You’re sharing your screen" : nil) {
                            badge(text, "rectangle.on.rectangle")
                        }
                        if call.isMuted { badge("You’re muted", "mic.slash.fill") }
                    }
                    .padding(10)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if others.count == 1, others[0].isMuted, !call.phase.isOver {
                    Image(systemName: "mic.slash.fill").foregroundStyle(.red)
                        .help("\(others[0].name) is muted")
                        .frame(width: 26, height: 26)
                        .background(.black.opacity(0.6), in: Circle())
                        .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            if others.count > 1 { participants(others) }
        }
        .padding(.horizontal, 12)
    }

    private var endedMessage: some View {
        VStack(spacing: 14) {
            Text(call.phase.label).font(.title3).multilineTextAlignment(.center)
                .textSelection(.enabled).frame(maxWidth: 440)
            if case .failed(let reason) = call.phase, let url = CallMediaError.settings(for: reason) {
                Link("Open System Settings", destination: url)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.16))
    }

    private var demoStage: some View {
        let showVideo = call.isVideoOn || media.sharing
        let speaker = showVideo ? nil : call.participants.first { $0.isSpeaking }
        let others = call.participants.filter { !$0.isSelf && $0.id != speaker?.id }
        return VStack(spacing: 8) {
            ZStack {
                CallWebView(store: store, call: call, media: media)
                    .opacity(showVideo ? 1 : 0)
                if !showVideo {
                    VStack(spacing: 14) {
                        Avatar(name: speaker?.name ?? store.me.displayName, size: 92)
                        if let speaker { Text(speaker.name).font(.title2.weight(.medium)) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.16))
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 6) {
                    if call.isMuted { Image(systemName: "mic.slash.fill").foregroundStyle(.red) }
                    if call.isHandRaised { Image(systemName: "hand.raised.fill").foregroundStyle(.yellow) }
                    Text(media.sharing ? "Sharing your screen" : "You")
                    if let status = media.status { Text("·  \(status)").foregroundStyle(.secondary) }
                }
                .font(.callout)
                .padding(.horizontal, 10).frame(height: 26)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .onChange(of: call.isScreenSharing) { if !call.isScreenSharing { media.sharing = false } }

            if !others.isEmpty { participants(others) }
        }
        .padding(.horizontal, 12)
    }

    private func badge(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.callout)
            .padding(.horizontal, 10).frame(height: 26)
            .background(.black.opacity(0.6), in: Capsule())
    }

    private func participants(_ people: [CallParticipant]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(people) { person in
                    VStack(spacing: 8) {
                        Avatar(name: person.name, size: 46)
                        HStack(spacing: 5) {
                            if person.isHandRaised { Image(systemName: "hand.raised.fill").foregroundStyle(.yellow) }
                            if person.isMuted { Image(systemName: "mic.slash.fill").foregroundStyle(.red) }
                            Text(person.name).lineLimit(1)
                        }
                        .font(.callout)
                    }
                    .frame(width: 152, height: 104)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        if person.isSpeaking { RoundedRectangle(cornerRadius: 10).strokeBorder(.green, lineWidth: 2) }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .frame(height: 104)
        .defaultScrollAnchor(.center)
    }

    private var roster: some View {
        List(call.participants.sorted { ($0.isHandRaised ? 0 : 1, $0.name) < ($1.isHandRaised ? 0 : 1, $1.name) }) { person in
            HStack(spacing: 8) {
                Avatar(name: person.name, size: 24)
                Text(person.isSelf ? "\(person.name) (you)" : person.name).lineLimit(1)
                Spacer()
                if person.isHandRaised { Image(systemName: "hand.raised.fill").foregroundStyle(.yellow) }
                if person.isScreenSharing { Image(systemName: "rectangle.on.rectangle") }
                Image(systemName: person.isVideoOn ? "video.fill" : "video.slash.fill").foregroundStyle(.secondary)
                Image(systemName: person.isMuted ? "mic.slash.fill" : "mic.fill")
                    .foregroundStyle(person.isMuted ? .red : .secondary)
            }
        }
        .frame(width: 300, height: min(420, CGFloat(call.participants.count) * 34 + 16))
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if !call.phase.isOver { DeviceButtons(store: store, call: call) }
            if call.webLink == nil, !call.phase.isOver {
                if call.isVideoOn {
                    Button("Effects", systemImage: "camera.filters") { AVCaptureDevice.showSystemUserInterface(.videoEffects) }
                        .help("Background blur, Portrait, Studio Light and Center Stage")
                }
                Menu { DeviceMenu() } label: { Image(systemName: "slider.horizontal.3") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .padding(.horizontal, 12).frame(height: 36)
                    .background(.white.opacity(0.13), in: Capsule())
                    .help("Microphone, speaker and camera")
            }
            if call.canRaiseHand {
                Button(call.isHandRaised ? "Lower hand" : "Raise hand", systemImage: "hand.raised.fill",
                       action: store.toggleHandRaise)
                    .foregroundStyle(call.isHandRaised ? .yellow : .white)
            }
            if case .native = call.transport, call.participants.count > 2, !call.phase.isOver {
                Button("People \(call.participants.count)", systemImage: "person.2.fill") { showsPeople.toggle() }
                    .popover(isPresented: $showsPeople) { roster }
            }
            if call.phase.isOver {
                Button("Close", action: store.endCall)
            } else {
                IconButton("Leave call", "phone.down.fill", tint: .red, size: 36, action: store.endCall)
            }
        }
        .buttonStyle(CallButtonStyle())
        .padding(.vertical, 14)
    }
}

private struct CallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12).frame(height: 36)
            .background(.white.opacity(configuration.isPressed ? 0.25 : 0.13), in: Capsule())
    }
}

struct DeviceButtons: View {
    let store: AppStore
    let call: CallSession
    var menu = false
    @Environment(CallMedia.self) private var media

    var body: some View {
        let ours = call.webLink == nil
        let muted = ours ? call.isMuted : media.microphone == .muted
        let video = ours ? call.isVideoOn : media.camera == .active
        if ours || media.microphone != .none {
            Button(muted ? "Unmute" : "Mute", systemImage: muted ? "mic.slash.fill" : "mic.fill") {
                media.toggleMute(store)
            }
            .keyboardShortcut(menu ? KeyboardShortcut("m", modifiers: [.command, .shift]) : nil)
            .foregroundStyle(muted ? Color.red : .primary)
            .help(muted ? "Unmute microphone (⇧⌘M)" : "Mute microphone (⇧⌘M)")
        }
        if ours || media.camera != .none {
            Button(video ? "Stop video" : "Start video", systemImage: video ? "video.fill" : "video.slash.fill") {
                media.toggleVideo(store)
            }
            .keyboardShortcut(menu ? KeyboardShortcut("v", modifiers: [.command, .shift]) : nil)
            .help(video ? "Stop camera (⇧⌘V)" : "Start camera (⇧⌘V)")
        }
        if ours, !call.phase.isOver {
            Button(call.isScreenSharing ? "Stop sharing" : "Share screen", systemImage: "rectangle.on.rectangle",
                   action: store.toggleScreenShare)
                .keyboardShortcut(menu ? KeyboardShortcut("s", modifiers: [.command, .shift]) : nil)
                .foregroundStyle(call.isScreenSharing ? Color.green : .primary)
                .disabled(call.phase != .connected && !call.isScreenSharing)
                .help(call.isScreenSharing ? "Stop sharing (⇧⌘S)" : "Share your screen (⇧⌘S)")
        }
    }
}

/// Device pickers plus the system’s video effects and microphone modes, which apply to WebKit’s capture too.
struct DeviceMenu: View {
    @Environment(CallMedia.self) private var media

    var body: some View {
        ForEach(MediaDevice.Kind.allCases, id: \.self) { kind in
            let devices = media.devices.filter { $0.kind == kind }
            if let current = devices.first(where: \.selected) ?? devices.first {
                Picker(kind.title, selection: Binding { current.label } set: { media.choose(kind, $0) }) {
                    ForEach(devices) { Text($0.label).tag($0.label) }
                }
                .pickerStyle(.inline)
            }
        }
        Divider()
        Button("Video Effects…") { AVCaptureDevice.showSystemUserInterface(.videoEffects) }
        Button("Microphone Mode…") { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
    }
}

private extension CallMediaError {
    /// The privacy pane in System Settings that fixes the error with this message.
    static func settings(for message: String) -> URL? {
        let panes: [(Self, String)] = [(.microphoneDenied, "Microphone"), (.camera, "Camera"), (.screen, "ScreenCapture")]
        guard let pane = panes.first(where: { $0.0.errorDescription == message })?.1 else { return nil }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")
    }
}
