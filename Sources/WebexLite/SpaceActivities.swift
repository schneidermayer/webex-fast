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
        let canManage = !space.isLocked || space.isModerator(store.me)
        let members = space.members.filter { space.kind != .direct || $0.id != store.me.id }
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
                    ForEach(members) { member in
                        let person = store.profile(member)
                        HStack(spacing: 12) {
                            Avatar(person, size: 38)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(person.displayName).fontWeight(.medium)
                                Text(person.email).textSelection(.enabled).foregroundStyle(.secondary)
                            }
                            if member.isModerator == true { Text("Moderator").foregroundStyle(.secondary) }
                            Spacer()
                            if space.kind != .direct && person.id != store.me.id && !person.email.isEmpty {
                                IconButton("Send a direct message", "bubble.left") {
                                    panels.sheet = .space(.direct, email: person.email)
                                }
                            }
                            if space.kind != .direct && (canManage || person.id == store.me.id) {
                                let own = person.id == store.me.id
                                IconButton(own ? "Leave space" : "Remove from space", own ? "rectangle.portrait.and.arrow.right" : "person.badge.minus") {
                                    removing = member
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .alert(removing?.id == store.me.id ? "Leave space?" : "Remove from space?",
               isPresented: $removing.isPresent(), presenting: removing) { person in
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
    let roomId: String
    @State private var content: (files: [Message], links: [URL])?

    var body: some View {
        Group {
            if let content {
                shared(files: content.files, links: content.links)
            } else {
                ProgressView()
            }
        }
        .task(id: store.currentMessages) { content = await store.sharedContent(in: roomId) }
    }

    @ViewBuilder private func shared(files: [Message], links: [URL]) -> some View {
        if files.isEmpty && links.isEmpty {
            ContentUnavailableView("No shared files or links", systemImage: "doc.on.doc")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !files.isEmpty {
                        Text("Files").font(.headline)
                        ForEach(files) { message in
                            HStack {
                                ForEach(Array(message.files.enumerated()), id: \.element) { index, url in
                                    AttachmentView(store: store, message: message, index: index, url: url, height: 110)
                                }
                                Text(store.author(of: message).displayName).foregroundStyle(.secondary)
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

