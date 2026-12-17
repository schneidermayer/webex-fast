import AppKit
import SwiftUI
import WebexCore

extension PresenceStatus {
    var label: String {
        switch self {
        case .active: "Active"
        case .away: "Away"
        case .busy: "Busy"
        case .doNotDisturb: "Do not disturb"
        case .call: "On a call"
        case .meeting: "In a meeting"
        case .presenting: "Presenting"
        case .outOfOffice: "Out of office"
        case .offline: "Offline"
        case .unknown: ""
        }
    }

    var color: Color {
        switch self {
        case .active: .webexGreen
        case .busy, .doNotDisturb, .call, .meeting, .presenting: .red
        case .away, .outOfOffice: .orange
        case .offline, .unknown: .gray
        }
    }
}

extension Color {
    static let webexGreen = Color(red: 0.06, green: 0.51, blue: 0.38)
    static let webexBlue = Color(red: 0.03, green: 0.43, blue: 0.79)
}

private extension CGFloat {
    /// Two of the sizes that Webex offers, so avatars of similar size share one image.
    var avatarPixels: Int { self > 40 ? 192 : 80 }
}

struct Avatar: View {
    let name: String
    var status: PresenceStatus = .unknown
    var size: CGFloat = 30
    var image: URL?

    private static let palette: [Color] = [
        .webexBlue, .indigo, .purple, .webexGreen, Color(red: 0.69, green: 0.2, blue: 0.43),
        Color(red: 0.65, green: 0.33, blue: 0.09), Color(red: 0.04, green: 0.42, blue: 0.48),
    ]

    var body: some View {
        let color = Self.palette[name.utf8.reduce(0) { $0 + Int($1) } % Self.palette.count]
        Text(name.initials)
            .font(.system(size: size * 0.39, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: Circle())
            .overlay {
                if let image {
                    RemoteImage(key: image.absoluteString, pixels: size.avatarPixels) {
                        await ImageLoader.photo(image, pixels: size.avatarPixels)
                    }
                    .clipShape(Circle())
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if status != .unknown {
                    Circle().fill(status.color)
                        .overlay {
                            if status == .doNotDisturb { Capsule().fill(.white).frame(width: size / 5, height: 2) }
                        }
                        .frame(width: size / 3, height: size / 3)
                        .overlay(Circle().stroke(.background, lineWidth: 1.5))
                        .help(status.label)
                }
            }
            .accessibilityHidden(true)
    }
}

extension Avatar {
    init(_ person: Person, size: CGFloat = 30) {
        self.init(name: person.displayName, status: person.status, size: size, image: person.avatar)
    }
}

/// The other person’s photo for a direct message, or the picture of a space.
struct SpaceAvatar: View {
    let store: AppStore
    let space: Space
    var size: CGFloat = 30

    var body: some View {
        let peer = store.peer(of: space)
        Avatar(name: store.title(of: space), status: peer?.status ?? .unknown, size: size, image: peer?.avatar)
            .overlay {
                if let picture = store.pictures[space.id] {
                    RemoteImage(key: picture.url.absoluteString, pixels: size.avatarPixels) { await store.image(picture) }
                        .clipShape(Circle())
                }
            }
    }
}

struct IconButton: View {
    let title: String
    let icon: String
    let tint: Color?
    let size: CGFloat
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, _ icon: String, tint: Color? = nil, size: CGFloat = 28, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.51))
                .foregroundStyle(tint == nil ? Color.primary.opacity(0.82) : .white)
                .frame(width: size, height: size)
                .background(tint ?? .clear, in: Circle())
                .background(hovered ? Color.primary.opacity(0.11) : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

struct PillStyle: ButtonStyle {
    var selected = false
    var bordered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(selected ? .semibold : .medium)
            .foregroundStyle(selected || bordered ? .primary : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color.primary.opacity(selected || configuration.isPressed ? 0.16 : 0), in: Capsule())
            .overlay { if bordered { Capsule().stroke(.primary.opacity(0.35)) } }
            .contentShape(Capsule())
    }
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

extension Binding {
    func isPresent<T: Sendable>() -> Binding<Bool> where Value == T? {
        Binding<Bool>(get: { wrappedValue != nil }, set: { if !$0 { wrappedValue = nil } })
    }
}

extension View {
    func iconMenu() -> some View {
        menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
}
