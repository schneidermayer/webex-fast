import Foundation

struct RoapMessage: Equatable, Sendable {
    enum Kind: String, Sendable {
        case offer = "OFFER", answer = "ANSWER", ok = "OK", error = "ERROR"
        case offerRequest = "OFFER_REQUEST", offerResponse = "OFFER_RESPONSE"
        case relayRequest = "TURN_DISCOVERY_REQUEST", relayResponse = "TURN_DISCOVERY_RESPONSE"
    }

    static let tieBreaker = 0xffff_fffe
    static let noOK = "noOkInTransaction"
    static let relayRequest = RoapMessage(.relayRequest, seq: 0)

    let kind: Kind
    let seq: Int
    var sdp: String?
    var error: String?
    var tieBreaker: Int?
    var headers: [String] = []

    init(_ kind: Kind, seq: Int, sdp: String? = nil, error: String? = nil) {
        self.kind = kind
        self.seq = seq
        self.sdp = sdp
        self.error = error
        if kind == .offer { tieBreaker = Self.tieBreaker }
        if [.offer, .offerResponse, .relayRequest].contains(kind) { headers = ["includeAnswerInHttpResponse", Self.noOK] }
    }

    init?(_ json: JSON) {
        guard let kind = json.messageType.string.flatMap(Kind.init(rawValue:)), let seq = json.seq.int else { return nil }
        self.kind = kind
        self.seq = seq
        sdp = json.sdps.array.first?.string
        error = json.errorType.string
        tieBreaker = json.tieBreaker.int
        headers = json.headers.array.compactMap(\.string)
    }

    var json: JSON {
        var json: JSON = ["messageType": .string(kind.rawValue), "version": "2", "seq": .int(seq)]
        if let sdp { json["sdps"] = [.string(sdp)] }
        if let error { json["errorType"] = .string(error) }
        if let tieBreaker { json["tieBreaker"] = .int(tieBreaker) }
        if !headers.isEmpty { json["headers"] = .array(headers.map(JSON.string)) }
        return json
    }

    /// TURN servers for networks that block direct media.
    var relay: CallRelay? {
        func values(_ name: String) -> [String] {
            headers.filter { $0.hasPrefix("\(name)=") }.map { String($0.dropFirst(name.count + 1)) }.filter { !$0.isEmpty }
        }
        let urls = values("x-cisco-turn-url")
        guard !urls.isEmpty, let user = values("x-cisco-turn-username").last,
              let password = values("x-cisco-turn-password").last else { return nil }
        return CallRelay(urls: urls, username: user, password: password)
    }
}

public struct CallRelay: Equatable, Sendable {
    public let urls: [String]
    public let username: String
    public let password: String
}

/// Offer and answer sequencing. Only one transaction runs at a time; a further local offer waits for it.
struct Roap {
    enum Action: Equatable {
        case send(RoapMessage)
        case createOffer(restart: Bool, relay: CallRelay?)
        case createAnswer(String)
        case accept(String)
    }

    private enum Phase { case idle, creatingOffer, awaitingAnswer, accepting, creatingAnswer, awaitingOK }

    private var phase = Phase.idle
    private(set) var seq = 0
    private(set) var failed = false
    private var pending: (restart: Bool, relay: CallRelay?)?
    private var needsOK = false
    private var responding = false
    private var restarting = false
    private var retries = 0

    var settled: Bool { phase == .idle && pending == nil }

    mutating func negotiate(restart: Bool = false, relay: CallRelay? = nil) -> [Action] {
        pending = (restart || pending?.restart == true, relay ?? pending?.relay)
        return next()
    }

    private mutating func next() -> [Action] {
        guard phase == .idle, let offer = pending else { return [] }
        pending = nil
        failed = false
        seq += 1
        retries = 0
        phase = .creatingOffer
        restarting = offer.restart
        return [.createOffer(restart: offer.restart, relay: offer.relay)]
    }

    mutating func offered(_ sdp: String) -> [Action] {
        guard phase == .creatingOffer else { return [] }
        if let offer = pending, !responding {
            pending = nil
            restarting = restarting || offer.restart
            return [.createOffer(restart: restarting, relay: offer.relay)]
        }
        phase = .awaitingAnswer
        return [.send(RoapMessage(responding ? .offerResponse : .offer, seq: seq, sdp: sdp))]
    }

    mutating func answered(_ sdp: String) -> [Action] {
        guard phase == .creatingAnswer else { return [] }
        phase = .awaitingOK
        return [.send(RoapMessage(.answer, seq: seq, sdp: sdp))]
    }

    mutating func accepted() -> [Action] {
        guard phase == .accepting else { return [] }
        return (needsOK ? [.send(RoapMessage(.ok, seq: seq))] : []) + finish()
    }

    /// Ends the current transaction after a local or network error.
    mutating func abort(notify: Bool = false) -> [Action] {
        guard phase != .idle else { return [] }
        failed = true
        pending = nil
        return (notify ? [.send(RoapMessage(.error, seq: seq, error: "FAILED"))] : []) + finish()
    }

    private mutating func finish() -> [Action] {
        phase = .idle
        responding = false
        return next()
    }

    mutating func receive(_ message: RoapMessage) -> [Action] {
        func refuse(_ reason: String) -> [Action] { [.send(RoapMessage(.error, seq: message.seq, error: reason))] }
        if message.seq < seq { return message.kind == .error ? [] : refuse("OUT_OF_ORDER") }
        let repeated = message.seq == seq

        switch (message.kind, phase) {
        case (.offer, .idle), (.offerRequest, .idle):
            if repeated { return refuse("OUT_OF_ORDER") }
            seq = message.seq
            failed = false
            if message.kind == .offerRequest {
                phase = .creatingOffer
                responding = true
                retries = 0
                restarting = message.relay != nil
                return [.createOffer(restart: restarting, relay: message.relay)]
            }
            guard let sdp = message.sdp else { return refuse("FAILED") }
            phase = .creatingAnswer
            return [.createAnswer(sdp)]
        case (.offerRequest, .creatingOffer) where responding, (.offerRequest, .awaitingAnswer) where responding:
            return []
        case (.offer, .creatingOffer), (.offer, .awaitingAnswer),
             (.offerRequest, .creatingOffer), (.offerRequest, .awaitingAnswer):
            return refuse(message.tieBreaker == RoapMessage.tieBreaker ? "DOUBLECONFLICT" : "CONFLICT")
        case (.offer, .accepting), (.offerRequest, .accepting):
            return refuse(needsOK ? "INVALID_STATE" : "RETRY")
        case (.offer, .creatingAnswer), (.offer, .awaitingOK):
            return repeated ? [] : refuse(phase == .creatingAnswer ? "FAILED" : "INVALID_STATE")

        case (.answer, .awaitingAnswer):
            guard let sdp = message.sdp else { return abort(notify: true) }
            seq = message.seq
            retries = 0
            needsOK = !message.headers.contains(RoapMessage.noOK)
            phase = .accepting
            return [.accept(sdp)]
        case (.answer, .idle) where repeated:
            return [.send(RoapMessage(.ok, seq: seq))]
        case (.answer, .accepting) where repeated:
            return []

        case (.ok, .awaitingOK):
            seq = message.seq
            return finish()

        case (.error, .awaitingAnswer) where repeated:
            let retryable = ["DOUBLECONFLICT", "INVALID_STATE", "OUT_OF_ORDER", "RETRY"].contains(message.error)
            guard retryable, retries < 2 else { return abort() }
            retries += 1
            seq += 1
            phase = .creatingOffer
            return [.createOffer(restart: restarting, relay: nil)]
        case (.error, .awaitingOK) where repeated:
            return abort()

        case (.error, _), (.offerResponse, _), (.relayRequest, _), (.relayResponse, _):
            return []
        default:
            return refuse("INVALID_STATE")
        }
    }
}
