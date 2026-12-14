import SwiftUI
import WebKit
import WebexCore

struct CallMiniBar: View {
    let store: AppStore
    let call: CallSession

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.webexGreen).frame(width: 8, height: 8)
            Text(call.title).fontWeight(.semibold).lineLimit(1)
            Text(call.startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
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

struct CallStageView: View {
    let store: AppStore
    let call: CallSession
    @Environment(CallMedia.self) private var media

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(call.title).font(.headline).lineLimit(1)
                Text(call.startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if let url = call.webLink {
                    Link("Open in browser", destination: url)
                }
                Button("Back to chat", systemImage: "chevron.down") { store.isCallMinimized = true }
                    .buttonStyle(PillStyle(selected: true))
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            if let error = media.error {
                Text(error).font(.callout).foregroundStyle(.orange).padding(.bottom, 8)
            }
            if call.webLink == nil {
                demoStage
            } else {
                CallWebView(store: store, call: call, media: media)
            }
            controls
        }
        .foregroundStyle(.white)
        .background(Color(white: 0.095))
        .environment(\.colorScheme, .dark)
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

            if !others.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(others) { person in
                            VStack(spacing: 8) {
                                Avatar(name: person.name, size: 46)
                                HStack(spacing: 5) {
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
        }
        .padding(.horizontal, 12)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            DeviceButtons(store: store, call: call)
            if call.webLink == nil {
                Button(call.isScreenSharing ? "Stop sharing" : "Share", systemImage: "rectangle.on.rectangle",
                       action: store.toggleScreenShare)
                    .foregroundStyle(call.isScreenSharing ? .green : .white)
                Button(call.isHandRaised ? "Lower hand" : "Raise hand", systemImage: "hand.raised.fill",
                       action: store.toggleHandRaise)
                    .foregroundStyle(call.isHandRaised ? .yellow : .white)
            }
            IconButton("Leave call", "phone.down.fill", tint: .red, size: 36, action: store.endCall)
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
        let demo = call.webLink == nil
        let muted = demo ? call.isMuted : media.microphone == .muted
        let video = demo ? call.isVideoOn : media.camera == .active
        if demo || media.microphone != .none {
            Button(muted ? "Unmute" : "Mute", systemImage: muted ? "mic.slash.fill" : "mic.fill") {
                media.toggleMute(store)
            }
            .keyboardShortcut(menu ? KeyboardShortcut("m", modifiers: [.command, .shift]) : nil)
            .foregroundStyle(muted ? Color.red : .primary)
            .help(muted ? "Unmute microphone (⇧⌘M)" : "Mute microphone (⇧⌘M)")
        }
        if demo || media.camera != .none {
            Button(video ? "Stop video" : "Start video", systemImage: video ? "video.fill" : "video.slash.fill") {
                media.toggleVideo(store)
            }
            .keyboardShortcut(menu ? KeyboardShortcut("v", modifiers: [.command, .shift]) : nil)
            .help(video ? "Stop camera (⇧⌘V)" : "Start camera (⇧⌘V)")
        }
    }
}
