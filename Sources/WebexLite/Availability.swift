import SwiftUI
import WebexCore

struct AvailabilityButton: View {
    let store: AppStore
    @Environment(Panels.self) private var panels
    @State private var showing = false
    @State private var hovered = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 8) {
                Avatar(store.me)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.me.displayName).fontWeight(.medium)
                    Text(store.me.status.accountLabel).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .frame(height: 40)
            .background(.primary.opacity(showing || hovered ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, -7)
        .onHover { hovered = $0 }
        .accessibilityLabel(store.me.displayName)
        .accessibilityValue(store.me.status.accountLabel)
        .help("Availability and settings")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(spacing: 2) {
                HStack(spacing: 12) {
                    Avatar(store.me, size: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.me.displayName).font(.system(size: 15, weight: .semibold))
                        Text(store.me.email).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                Divider().padding(.vertical, 4)
                action("Available now", "circle.fill", color: .webexGreen,
                       checked: store.presenceMode != .away && store.me.status == .active) {
                    store.setPresenceMode(.automatic)
                    showing = false
                }
                action("Away", "clock.fill", color: .orange, checked: store.presenceMode == .away) {
                    store.setPresenceMode(.away)
                }
                Divider().padding(.vertical, 4)
                PresenceSettings(store: store).padding(.horizontal, 12).padding(.vertical, 5)
                Divider().padding(.vertical, 4)
                action("Settings…", "gearshape", shortcut: "⌘,") {
                    showing = false
                    panels.sheet = .account
                }
            }
            .frame(width: 278)
            .padding(8)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func action(_ title: String, _ symbol: String, color: Color = .primary,
                        checked: Bool = false, shortcut: String? = nil, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(color).frame(width: 18)
                Text(title)
                Spacer()
                if checked { Image(systemName: "checkmark").fontWeight(.semibold) }
                if let shortcut { Text(shortcut).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(ProfileRowStyle())
    }
}

private struct ProfileRowStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.14 : hovered ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 7))
            .onHover { hovered = $0 }
    }
}

extension PresenceStatus {
    var accountLabel: String { self == .unknown ? "Unknown" : label }
}

struct PresenceSettings: View {
    let store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(isOn: Binding(
                get: { store.presenceMode == .keepGreen },
                set: { store.setPresenceMode($0 ? .keepGreen : .automatic) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep green").fontWeight(.medium)
                    Text("Stay available while idle").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .tint(.webexGreen)
            .accessibilityLabel("Keep green")
            if store.presenceMode == .away {
                Text(store.mode == .demo || store.me.status == .away
                     ? "Activity updates paused." : "Updates paused. Away can take about 10 min.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = store.presenceError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }
}
