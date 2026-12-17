import Foundation

/// Signed-in access to the Webex services behind the official apps: conversations, encryption and calls.
actor WebexServices {
    struct Device: Sendable {
        let url: URL
        let socket: URL
        let userId: String
    }

    struct Failure: LocalizedError {
        let status: Int
        let code: Int?
        let message: String?
        var isRefusal: Bool { [403, 404, 405, 410].contains(status) }
        var errorDescription: String? { "Webex service error \(status)\(message.map { ": \($0)" } ?? "")" }
    }

    /// Where each service runs.
    private struct Catalog {
        let links: [String: URL]
        /// The preferred host of each `cluster:service`.
        let hosts: [String: String]

        init(_ json: JSON) {
            links = json.serviceLinks.fields.compactMapValues(\.url)
            let entries = json.hostCatalog.fields.values.flatMap(\.array).compactMap { entry in
                entry.priority.int.flatMap { $0 > 0 ? (entry, $0) : nil }
            }
            hosts = entries.sorted { $0.1 < $1.1 }.reduce(into: [:]) { hosts, entry in
                guard let id = entry.0.id.string, hosts[id] == nil else { return }
                hosts[id] = entry.0.host.string
            }
        }
    }

    let access: @Sendable () async throws -> String
    private let session: URLSession
    private var catalog: Task<Catalog, Error>?
    private var site: URL?
    private var registration: Task<Device, Error>?
    private var encryption: Task<KMSClient, Error>?

    init(session: URLSession, access: @escaping @Sendable () async throws -> String) {
        self.session = session
        self.access = access
    }

    static func trusts(_ url: URL) -> Bool {
        guard ["https", "wss"].contains(url.scheme), url.user == nil, let host = url.host?.lowercased() else { return false }
        return [".wbx2.com", ".webex.com", ".ciscospark.com"].contains { host.hasSuffix($0) }
    }

    @discardableResult
    func send(_ method: String, _ url: URL, query: [String: String] = [:], body: JSON? = nil,
              headers: [String: String] = [:]) async throws -> (JSON, HTTPURLResponse) {
        var target = query.isEmpty ? url : url.appending(queryItems: query.sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) })
        for _ in 0..<5 {
            guard Self.trusts(target) else { throw URLError(.badURL) }
            var request = URLRequest(url: target)
            request.httpMethod = method
            request.setValue("Bearer \(try await access())", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("webex-lite_\(UUID().uuidString)", forHTTPHeaderField: "TrackingID")
            request.setValue("true", forHTTPHeaderField: "cisco-no-http-redirect")
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try body.data
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let reply = (try? JSON(data)) ?? .null
            // Requests for another cluster are answered with its address instead of an HTTP redirect.
            if let next = http.value(forHTTPHeaderField: "cisco-location").flatMap(URL.init(string:))
                ?? (reply.errorCode.int == 2_000_002 ? reply.location.url : nil) {
                target = next
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw Failure(status: http.statusCode, code: reply.errorCode.int, message: reply.message.string)
            }
            return (reply, http)
        }
        throw URLError(.httpTooManyRedirects)
    }

    func data(_ url: URL) async throws -> Data {
        guard Self.trusts(url) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(try await access())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func services() async throws -> Catalog {
        if let catalog { return try await catalog.value }
        let task = Task {
            Catalog(try await send("GET", URL(string: "https://u2c.svc.webex.com/u2c/api/v1/catalog")!, query: ["format": "hostmap"]).0)
        }
        catalog = task
        do { return try await task.value } catch { catalog = nil; throw error }
    }

    /// `cluster` is the middle part of a public room id, for rooms hosted in another region.
    func address(of service: String, cluster: String? = nil) async throws -> URL {
        let services = try await services()
        guard let home = services.links[service], Self.trusts(home) else {
            throw WebexError.invalidInput("Webex doesn’t offer \(service) for this account.")
        }
        guard let cluster, cluster != "us" else { return home }
        for id in ["\(cluster):\(service)", "\(cluster):identityLookup"] {
            guard let host = services.hosts[id] else { continue }
            var parts = URLComponents(url: home, resolvingAgainstBaseURL: false)
            parts?.host = host
            if let url = parts?.url, Self.trusts(url) { return url }
        }
        return home
    }

    func meetingSite() async throws -> URL {
        if let site { return site }
        let user = try await send("GET", address(of: "identity").appending(path: "identity/scim/v1/Users/me")).0
        let preferred = user.userPreferences.array.compactMap(\.string)
            .first { $0.contains("preferredWebExSite") }?.split(separator: "\"").last.map(String.init)
        let names = [preferred].compactMap { $0 } + user.trainSiteNames.array.compactMap(\.string)
        guard let found = names.lazy.compactMap({ URL(string: "https://\($0.prefix { $0 != "#" })") }).first(where: Self.trusts) else {
            throw WebexError.invalidInput("Your account has no Webex meeting site.")
        }
        site = found
        return found
    }

    func device() async throws -> Device {
        if let registration { return try await registration.value }
        let task = Task { try await register() }
        registration = task
        do { return try await task.value } catch { registration = nil; throw error }
    }

    /// The next connection registers again, in case this device expired.
    func forgetDevice() {
        registration = nil
        encryption = nil
    }

    private func register() async throws -> Device {
        let body: JSON = [
            "deviceName": "webex-lite", "deviceType": "DESKTOP", "model": "macOS", "localizedModel": "macOS",
            "systemName": "macOS", "systemVersion": .string(ProcessInfo.processInfo.operatingSystemVersionString),
            "name": "webex-lite",
        ]
        let defaults = UserDefaults.standard
        if let saved = defaults.url(forKey: "device"),
           let (reply, _) = try? await send("PUT", saved, body: body), let device = Self.device(reply) {
            return device
        }
        let (reply, _) = try await send("POST", address(of: "wdm").appending(path: "devices"), body: body)
        guard let device = Self.device(reply) else { throw URLError(.badServerResponse) }
        defaults.set(device.url, forKey: "device")
        return device
    }

    private static func device(_ reply: JSON) -> Device? {
        guard let url = reply["url"].url, let socket = reply.webSocketUrl.url, let user = reply.userId.string,
              trusts(url), trusts(socket), socket.scheme == "wss" else { return nil }
        return Device(url: url, socket: socket, userId: user)
    }

    func keys() async throws -> KMSClient {
        if let encryption { return try await encryption.value }
        let task = Task {
            async let base = address(of: "encryption")
            let device = try await device()
            return KMSClient(services: self, base: try await base, device: device)
        }
        encryption = task
        do { return try await task.value } catch { encryption = nil; throw error }
    }
}
