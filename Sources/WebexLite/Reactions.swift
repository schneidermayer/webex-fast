import SwiftUI
import WebexCore

struct ReactionBar: View {
    let store: AppStore
    let message: Message
    let reactions: [Reaction]
    @State private var picking = false

    var body: some View {
        FlowLayout(spacing: 5) {
            ForEach(reactions) { reaction in
                Button { Task { await store.toggleReaction(reaction.name, on: message) } } label: {
                    HStack(spacing: 5) {
                        Text(reaction.emoji)
                        Text(reaction.count, format: .number).font(.callout).monospacedDigit()
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(reaction.isMine ? Color.accentColor.opacity(0.18) : .primary.opacity(0.05), in: Capsule())
                    .overlay(Capsule().stroke(reaction.isMine ? Color.accentColor : .primary.opacity(0.25)))
                    .contentShape(Capsule())
                }
                .help(names(reaction))
                .accessibilityLabel("\(reaction.emoji) \(reaction.count), \(names(reaction))")
            }
            Button { picking = true } label: {
                Image(systemName: "face.smiling").foregroundStyle(.secondary)
                    .frame(width: 30, height: 24)
                    .overlay(Capsule().stroke(.primary.opacity(0.2)))
                    .contentShape(Capsule())
            }
            .help("Add reaction")
            .accessibilityLabel("Add reaction")
            .popover(isPresented: $picking) { ReactionPicker(store: store, message: message, shown: $picking) }
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
    }

    private func names(_ reaction: Reaction) -> String {
        let people = reaction.people.map { $0 == store.me.id ? "You" : store.people[$0]?.displayName ?? "Webex user" }
        let hidden = reaction.count - people.count
        return (hidden > 0 ? people + ["\(hidden) more"] : people).formatted(.list(type: .and))
    }
}

struct ReactionPicker: View {
    let store: AppStore
    let message: Message
    @Binding var shown: Bool

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 6), spacing: 4) {
            ForEach(Reaction.choices, id: \.self) { emoji in
                Button {
                    shown = false
                    Task { await store.toggleReaction(Reaction.name(for: emoji), on: message) }
                } label: {
                    Text(emoji).font(.system(size: 20)).frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
    }
}

struct SeenBy: View {
    let people: [Person]
    private static let limit = 10

    var body: some View {
        HStack(spacing: 5) {
            Text("Seen by").font(.caption).foregroundStyle(.secondary)
            ForEach(people.prefix(Self.limit)) { person in
                Avatar(person, size: 20).help(person.displayName)
            }
            if people.count > Self.limit {
                Text("+\(people.count - Self.limit)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
        }
        .help(people.map(\.displayName).formatted(.list(type: .and)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Seen by \(people.map(\.displayName).formatted(.list(type: .and)))")
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 9).padding(.bottom, 4)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, arrange(subviews, width: bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var origin = CGPoint.zero
        var size = CGSize.zero
        var row: CGFloat = 0
        for view in subviews {
            let item = view.sizeThatFits(.unspecified)
            if origin.x > 0, origin.x + item.width > width {
                origin = CGPoint(x: 0, y: origin.y + row + spacing)
                row = 0
            }
            points.append(origin)
            origin.x += item.width + spacing
            row = max(row, item.height)
            size = CGSize(width: max(size.width, origin.x - spacing), height: origin.y + row)
        }
        return (points, size)
    }
}
