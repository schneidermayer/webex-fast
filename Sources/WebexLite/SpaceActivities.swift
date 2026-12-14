import SwiftUI
import WebexCore

struct PeopleView: View {
    let store: AppStore
    let space: Space
    @Environment(Panels.self) private var panels
    @State private var email = ""
    @State private var inviting = false
    @State private var removing: Person?

    var body: some View {
        let canManage = !space.isLocked || space.members.contains { $0.id == store.me.id && $0.isModerator == true }
        let people = space.members.filter { space.kind != .direct || $0.id != store.me.id }
        VStack(spacing: 14) {
            if space.kind != .direct && canManage {
                HStack {
                    TextField("Invite by email", text: $email).textFieldStyle(.roundedBorder)
                    Button("Add person") {
                        inviting = true
                        Task {
                            if await store.invite(email, to: space.id) { email = "" }
                            inviting = false
                        }
                    }
                    .disabled(inviting || !email.trimmed.isEmail)
                }
            }
            ScrollView {
                LazyVStack(spacing: 13) {
                    ForEach(people) { person in
                        HStack(spacing: 12) {
                            Avatar(name: person.displayName, status: person.status, size: 38, image: person.avatar)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(person.displayName).fontWeight(.medium)
                                Text(person.email).textSelection(.enabled).foregroundStyle(.secondary)
                            }
                            if person.isModerator == true { Text("Moderator").foregroundStyle(.secondary) }
                            Spacer()
                            if space.kind != .direct && person.id != store.me.id && !person.email.isEmpty {
                                IconButton("Send a direct message", "bubble.left") {
                                    panels.sheet = .space(.direct, email: person.email)
                                }
                            }
                            if space.kind != .direct && (canManage || person.id == store.me.id) {
                                let own = person.id == store.me.id
                                IconButton(own ? "Leave space" : "Remove from space", own ? "rectangle.portrait.and.arrow.right" : "person.badge.minus") {
                                    removing = person
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .alert(removing?.id == store.me.id ? "Leave space?" : "Remove from space?",
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { person in
            Button(person.id == store.me.id ? "Leave" : "Remove", role: .destructive) {
                Task { await store.remove(person, from: space.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { person in
            Text(person.id == store.me.id ? space.title : "\(person.displayName) will lose access to \(space.title).")
        }
        .task(id: space.id) { if store.mode == .live { await store.loadMembers(of: space.id) } }
    }
}

struct ContentView: View {
    let store: AppStore
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private var links: [URL] {
        var seen = Set<URL>()
        return store.currentMessages.reversed().flatMap { message in
            let text = message.text
            let matches = Self.detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
            return matches.compactMap(\.url).filter {
                ($0.scheme == "https" || $0.scheme == "http") && seen.insert($0).inserted
            }
        }
    }

    var body: some View {
        let files = store.currentMessages.reversed().filter { !$0.files.isEmpty }
        let links = links
        if files.isEmpty && links.isEmpty {
            ContentUnavailableView("No shared files or links", systemImage: "doc.on.doc")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !files.isEmpty {
                        Text("Files").font(.headline)
                        ForEach(files) { message in
                            HStack {
                                ForEach(message.files, id: \.self) { AttachmentButton(store: store, url: $0) }
                                Text(message.personName).foregroundStyle(.secondary)
                                Text(message.created, style: .date).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !links.isEmpty {
                        Text("Links").font(.headline)
                        ForEach(links, id: \.self) { url in
                            Link(url.absoluteString, destination: url).lineLimit(2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
            }
        }
    }
}

struct AttachmentButton: View {
    let store: AppStore
    let url: URL
    @State private var downloading = false

    var body: some View {
        Button {
            downloading = true
            Task {
                defer { downloading = false }
                guard let file = await store.download(url) else { return }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = file.name
                guard await panel.begin() == .OK, let destination = panel.url else { return }
                do { try await file.save(to: destination) }
                catch { store.errorBanner = error.localizedDescription }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "doc.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 42, height: 44).background(Color.webexBlue)
                Text(store.mode == .demo ? url.lastPathComponent : "Webex file")
                    .fontWeight(.medium).lineLimit(1).frame(minWidth: 105, alignment: .leading)
                Image(systemName: downloading ? "hourglass" : "arrow.down.circle.fill").font(.title2)
            }
            .padding(.trailing, 10)
            .background(.primary.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .disabled(downloading)
        .help("Save file")
    }
}
