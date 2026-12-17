import SwiftUI
import WebexCore

struct NewSpaceSheet: View {
    let store: AppStore
    @State var kind: SpaceKind = .group
    @State var email = ""
    @State var teamId: String?
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var message = ""
    @State private var newTeam = ""
    @State private var isPublic = false
    @State private var purpose = ""
    @State private var working = false

    private var valid: Bool {
        switch kind {
        case .direct: email.trimmed.isEmail && !message.trimmed.isEmpty
        case .group: !title.trimmed.isEmpty && (!isPublic || !purpose.trimmed.isEmpty) && (email.trimmed.isEmpty || email.trimmed.isEmail)
        case .channel: !title.trimmed.isEmpty && teamId != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(kind == .direct ? "Send a direct message" : "Create a space").font(.title2.bold())
            Picker("Type", selection: $kind) {
                Text("Direct").tag(SpaceKind.direct)
                Text("Group").tag(SpaceKind.group)
                Text("Team space").tag(SpaceKind.channel)
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            if kind != .direct { TextField("Space name", text: $title) }
            if kind == .channel {
                Picker("Team", selection: $teamId) {
                    if teamId == nil { Text("Select a team").tag(nil as String?) }
                    ForEach(store.teams) { team in Text(team.name).tag(Optional(team.id)) }
                }
                HStack {
                    TextField("New team name", text: $newTeam)
                    Button("Create team") {
                        working = true
                        Task {
                            if let team = await store.createTeam(name: newTeam) {
                                teamId = team.id
                                newTeam = ""
                            }
                            working = false
                        }
                    }
                    .disabled(newTeam.trimmed.isEmpty)
                }
            } else {
                TextField(kind == .direct ? "Email address" : "Invite by email (optional)", text: $email)
                if kind == .direct {
                    TextField("Write a message", text: $message, axis: .vertical).lineLimit(3...6)
                } else {
                    Toggle("Make this space public", isOn: $isPublic)
                    if isPublic {
                        TextField("Describe this space", text: $purpose, axis: .vertical).lineLimit(2...4)
                        Text("Anyone in your organization can find and join this space.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let error = store.errorBanner { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(kind == .direct ? "Send" : "Create") {
                    working = true
                    Task {
                        let success = if kind == .direct {
                            await store.sendDirect(to: email, text: message)
                        } else {
                            await store.createSpace(title: title, teamId: kind == .channel ? teamId : nil,
                                                    inviteEmail: kind == .group ? email : "",
                                                    publicDescription: kind == .group && isPublic ? purpose : nil)
                        }
                        working = false
                        if success { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(working)
        .padding(24)
        .frame(width: 420)
        .onAppear { if teamId == nil { teamId = store.teams.first?.id } }
    }
}

struct PublicSpacesSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var spaces: [Space]?
    @State private var query = ""
    @State private var joining = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Explore public spaces").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField("Search by name or description", text: $query).textFieldStyle(.roundedBorder)
            if let spaces {
                let matches = spaces.filter {
                    query.isEmpty || $0.title.localizedStandardContains(query)
                        || $0.publicDescription?.localizedStandardContains(query) == true
                }
                if matches.isEmpty {
                    ContentUnavailableView("No matching spaces", systemImage: "globe")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 16) {
                            ForEach(matches) { room in
                                HStack(spacing: 12) {
                                    Avatar(name: room.title)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(room.title).fontWeight(.semibold)
                                        Text(room.publicDescription ?? "").foregroundStyle(.secondary).lineLimit(3)
                                    }
                                    Spacer()
                                    if let joined = store.spaces.first(where: { $0.id == room.id }) {
                                        Button("Open") {
                                            dismiss()
                                            Task { await store.selectSpace(joined) }
                                        }
                                    } else {
                                        Button("Join") {
                                            joining = true
                                            Task {
                                                if await store.join(room) { dismiss() }
                                                joining = false
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let error = store.errorBanner { Text(error).foregroundStyle(.red) }
        }
        .padding(24)
        .frame(width: 480, height: 360)
        .disabled(joining)
        .task { spaces = await store.discoverSpaces() }
    }
}
