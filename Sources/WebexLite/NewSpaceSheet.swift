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
    @State private var working = false

    private var valid: Bool {
        switch kind {
        case .direct: email.trimmed.isEmail && !message.trimmed.isEmpty
        case .group: !title.trimmed.isEmpty && (email.trimmed.isEmpty || email.trimmed.isEmail)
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
                                                    inviteEmail: kind == .group ? email : "")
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
