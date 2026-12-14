import AuthenticationServices
import SwiftUI
import UserNotifications
import WebexCore

struct AccountSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("compactSidebar") private var compact = false
    @AppStorage("demoDevices") private var demoDevices = false
    @AppStorage("notifications") private var notifications = false
    @State private var requesting = false
    @Environment(\.webAuthenticationSession) private var browser
    @State private var clientID = ""
    @State private var savedLogin: WebexLogin?
    @State private var setup = true
    @State private var secret = ""
    @State private var token = ""
    @State private var connecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Avatar(name: store.me.displayName, status: store.me.status, size: 44, image: store.me.avatar)
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.me.displayName).font(.title2.bold())
                    Text(store.me.email.isEmpty ? store.connectionStatus.rawValue : store.me.email)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if store.mode == .live || store.hasKeychainToken {
                    Button(store.mode == .live ? "Sign Out" : "Forget token") {
                        Task {
                            await store.signOut()
                            if !store.hasKeychainToken { dismiss() }
                        }
                    }
                }
            }
            Divider()
            Picker("Appearance", selection: $appearance) {
                ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            Toggle("Compact navigation", isOn: $compact)
            if AppDelegate.bundled {
                Toggle("Message notifications", isOn: Binding(get: { notifications }, set: setNotifications))
                    .disabled(requesting)
            }
            if store.mode == .demo {
                Toggle("Use camera and microphone in new demo calls", isOn: $demoDevices)
            }
            Divider()
            Text("Account & Connection").font(.headline)
            Text("Use your organization’s sign-in in the browser. Your browser may already be signed in.")
                .foregroundStyle(.secondary)
            DisclosureGroup("Set up a Webex integration", isExpanded: $setup) {
                VStack(alignment: .leading) {
                    Text("[Register an integration](https://developer.webex.com/my-apps/new/integration) with this redirect URI and scopes")
                    Text(WebexLogin.redirect).textSelection(.enabled)
                    Text(WebexLogin.scopes).textSelection(.enabled)
                    TextField("Client ID", text: $clientID)
                    SecureField("Client secret", text: $secret)
                    Text("Use your own integration. spark:all grants full account access. Credentials are saved in Keychain.").foregroundStyle(.secondary)
                }.font(.callout).textFieldStyle(.roundedBorder)
            }
            Button("Sign in with Webex") {
                connecting = true
                Task { await signIn() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(setup ? clientID.trimmed.isEmpty || secret.trimmed.isEmpty : savedLogin == nil)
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
        .onAppear {
            if store.hasKeychainToken, let saved = WebexLogin.saved() {
                savedLogin = saved
                setup = false
            }
        }
    }

    private func signIn() async {
        defer { connecting = false }
        store.errorBanner = nil
        guard let login = setup ? WebexLogin(clientID: clientID, secret: secret) : savedLogin else { return }
        do {
            let callback = try await browser.authenticate(using: login.authorizationURL,
                                                          callbackURLScheme: WebexLogin.scheme)
            if try await store.signIn(login, callback: callback) { dismiss() }
        } catch ASWebAuthenticationSessionError.canceledLogin {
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
                shortcut("New message / Space", "⌘ N   /   ⇧ ⌘ N")
                shortcut("Messaging, Groups, Teams", "⌘ 1 – 3")
                shortcut("Meetings, Calling, Contacts", "⌘ 4 – 6")
                shortcut("Refresh", "⌘ R")
                shortcut("Mute / Video", "⇧ ⌘ M   /   ⇧ ⌘ V")
                shortcut("Raise hand in demo", "⇧ ⌘ R")
                shortcut("Leave call", "⇧ ⌘ L")
                shortcut("Settings", "⌘ ,")
            }
            Divider()
            HStack {
                Link("Webex help", destination: URL(string: "https://help.webex.com")!)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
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
