import SwiftUI
import UserNotifications
import WebexCore

struct AccountSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("compactSidebar") private var compact = false
    @AppStorage("demoDevices") private var demoDevices = false
    @AppStorage("notifications") private var notifications = true
    @AppStorage("readReceipts") private var receipts = false
    @State private var requesting = false
    @State private var token = ""
    @State private var connecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Avatar(store.me, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(store.me.displayName).font(.title2.bold()).lineLimit(1)
                        Text(store.me.status.accountLabel).foregroundStyle(.secondary).fixedSize()
                    }
                    Text(store.me.email.isEmpty ? store.connectionStatus.rawValue : store.me.email)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if store.mode == .live || store.hasKeychainToken {
                    Button(store.mode == .live ? "Sign Out" : "Forget token") {
                        Task {
                            await store.signOut()
                            AttachmentView.removePreviews()
                            if !store.hasKeychainToken { dismiss() }
                        }
                    }
                }
            }
            PresenceSettings(store: store)
            Divider()
            Picker("Appearance", selection: $appearance) {
                ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            Toggle("Compact navigation", isOn: $compact)
            if AppDelegate.bundled {
                Toggle("Notifications", isOn: Binding(get: { notifications }, set: { setNotifications($0) }))
                    .disabled(requesting)
                    .task {
                        // Follow permission changes in System Settings.
                        if await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied {
                            notifications = false
                        }
                    }
            }
            Toggle("Let others see when I’ve read messages", isOn: $receipts)
                .onChange(of: receipts) {
                    store.sendsReceipts = receipts
                    Task { await store.sendReceipt() }
                }
            if store.mode == .demo {
                Toggle("Use camera and microphone in new demo calls", isOn: $demoDevices)
            }
            Divider()
            Text("Account & Connection").font(.headline)
            Text("Sign in with your Webex account. Tokens are stored in Keychain.")
                .foregroundStyle(.secondary)
            Button("Sign in with Webex") {
                connecting = true
                Task { await signIn() }
            }
            .buttonStyle(.borderedProminent)
            DisclosureGroup("Use an access token") {
                HStack {
                    SecureField("Personal or OAuth token", text: $token)
                    Button("Connect") {
                        connecting = true
                        Task {
                            let connected = await store.connectLive(token: token)
                            connecting = false
                            if connected { dismiss() }
                        }
                    }.disabled(token.trimmed.isEmpty)
                }
            }
            if let error = store.errorBanner { Text(error).foregroundStyle(.red) }
            HStack {
                if connecting { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .disabled(connecting)
        .padding(24)
        .frame(width: 480)
    }

    private func signIn() async {
        defer { connecting = false }
        store.errorBanner = nil
        do {
            let login = try await WebexLogin.begin()
            let callback = try await LoginBrowser.authenticate(using: login.authorizationURL)
            if try await store.signIn(login, code: login.code(from: callback)) { dismiss() }
        } catch is CancellationError {
            return
        } catch {
            store.errorBanner = error.localizedDescription
        }
    }

    private func setNotifications(_ enabled: Bool) {
        let center = UNUserNotificationCenter.current()
        guard enabled else {
            notifications = false
            center.removeAllDeliveredNotifications()
            return
        }
        requesting = true
        Task {
            defer { requesting = false }
            do {
                notifications = try await center.requestAuthorization(options: [.alert, .sound])
                if !notifications { store.errorBanner = "Allow notifications in System Settings." }
            } catch {
                store.errorBanner = error.localizedDescription
            }
        }
    }
}

struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard shortcuts").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 40, verticalSpacing: 9) {
                shortcut("Search", "⌘ K")
                shortcut("Search in space", "⌘ F")
                shortcut("Back / Forward", "⌘ [   /   ⌘ ]")
                shortcut("Previous / Next conversation", "⌥ ⌘ ↑   /   ⌥ ⌘ ↓")
                shortcut("Next unread conversation", "⇧ ⌘ U")
                shortcut("New message / Space", "⌘ N   /   ⇧ ⌘ N")
                shortcut("Edit last message", "↑ in empty composer")
                shortcut("Messaging, Groups, Teams", "⌘ 1 – 3")
                shortcut("Meetings, Calling, Contacts", "⌘ 4 – 6")
                shortcut("Refresh", "⌘ R")
                shortcut("Mute / Video / Share", "⇧ ⌘ M   /   ⇧ ⌘ V   /   ⇧ ⌘ S")
                shortcut("Raise hand in group call", "⇧ ⌘ R")
                shortcut("Leave call", "⇧ ⌘ L")
                shortcut("Settings", "⌘ ,")
                shortcut("Keyboard shortcuts", "⌘ /")
            }
            Divider()
            HStack {
                Link("Webex help", destination: URL(string: "https://help.webex.com")!)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
    }

    private func shortcut(_ action: String, _ key: String) -> some View {
        GridRow {
            Text(action)
            Text(key).foregroundStyle(.secondary)
        }
    }
}
