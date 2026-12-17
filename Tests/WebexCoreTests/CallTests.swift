import Foundation
import Testing
@testable import WebexCore

@MainActor
private final class FakeEngine: CallMediaEngine {
    var log: [String] = []
    var captureError: CallMediaError?
    var offerError: CallMediaError?
    var captureDelay = Duration.zero
    var needsOffer = false
    var relay: CallRelay?

    func capture(video: Bool, muted: Bool) async throws -> Bool {
        if let captureError { throw captureError }
        if captureDelay > .zero { try await Task.sleep(for: captureDelay) }
        log.append("capture")
        return video
    }
    func connect(relay: CallRelay?) async throws { self.relay = relay; log.append("connect") }
    func createOffer(restart: Bool, relay: CallRelay?) async throws -> String {
        if let offerError { throw offerError }
        log.append(restart ? "restart" : "offer")
        return CallServer.sdp
    }
    func createAnswer(to offer: String) async throws -> String { log.append("answer"); return CallServer.sdp }
    func accept(answer: String) async throws { log.append("accept") }
    func setMuted(_ muted: Bool) async { log.append(muted ? "mute" : "unmute") }
    func setVideo(_ on: Bool) async throws -> Bool { log.append("video"); return needsOffer }
    func startSharing() async throws -> Bool { log.append("share"); return true }
    func stopSharing() async { log.append("unshare") }
    func showShare(_ visible: Bool) async { log.append(visible ? "show" : "hide") }
    func close() { log.append("close") }
}

struct SDPTests {
    @Test func offersMatchWhatWebexExpects() throws {
        let lines = try SDP.outgoing(CallServer.sdp).components(separatedBy: "\r\n")
        #expect(!lines.contains { $0.hasPrefix("a=extmap:") })
        #expect(lines.filter { $0 == "b=TIAS:64000" }.count == 1)
        #expect(lines.filter { $0 == "b=TIAS:4000000" }.count == 2)
        #expect(lines.filter { $0 == "a=periodic-keyframes:20" }.count == 2)
        let connection = try #require(lines.firstIndex { $0.hasPrefix("c=") })
        #expect(lines[connection + 1] == "b=TIAS:64000")
        let slides = try #require(lines.firstIndex(of: "a=content:slides"))
        let secondVideo = try #require(lines.lastIndex { $0.hasPrefix("m=video") })
        #expect(slides > secondVideo)
        #expect(lines.filter { $0 == "a=content:slides" }.count == 1)
        #expect(lines.contains("a=fmtp:96 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f;max-fs=8192;max-mbps=245760"))
        #expect(lines.contains("a=fmtp:96 packetization-mode=1;profile-level-id=640c29;max-mbps=245760"))
        #expect(lines.contains("a=fmtp:97 apt=96"))
        #expect(lines.last == "")
    }

    @Test func answersLoseUnsupportedCandidates() {
        let sdp = SDP.incoming(CallServer.sdp)
        #expect(!sdp.contains("xTLS"))
        #expect(!sdp.contains("extmap"))
        #expect(sdp.components(separatedBy: "a=candidate:").count == 4)
        #expect(sdp.hasSuffix("\r\n"))
    }

    @Test(arguments: [("a=candidate:1 1 UDP 1 192.0.2.1 5000 typ host\r\n", ""), ("m=audio 5000", "m=audio 0"),
                      ("H264", "VP8"), ("a=ice-pwd:p\r\n", "")])
    func incompleteOffersAreRejected(part: String, replacement: String) {
        let sdp = CallServer.sdp.replacingOccurrences(of: part, with: replacement)
        #expect(throws: SDP.Invalid.self) { try SDP.outgoing(sdp) }
    }
}

struct RoapTests {
    private func answer(_ seq: Int, ok: Bool = false) -> RoapMessage {
        var message = RoapMessage(.answer, seq: seq, sdp: "answer")
        if !ok { message.headers = [RoapMessage.noOK] }
        return message
    }

    @Test func offersWaitForTheRunningTransaction() {
        var roap = Roap()
        #expect(roap.settled)
        #expect(roap.negotiate() == [.createOffer(restart: false, relay: nil)])
        #expect(roap.offered("sdp") == [.send(RoapMessage(.offer, seq: 1, sdp: "sdp"))])
        #expect(roap.negotiate() == [])
        #expect(roap.receive(answer(1, ok: true)) == [.accept("answer")])
        #expect(roap.accepted() == [.send(RoapMessage(.ok, seq: 1)), .createOffer(restart: false, relay: nil)])
        #expect(roap.offered("next") == [.send(RoapMessage(.offer, seq: 2, sdp: "next"))])
        #expect(roap.receive(answer(2)) == [.accept("answer")])
        #expect(roap.accepted() == [])
        #expect(roap.settled)
        #expect(roap.receive(answer(2)) == [.send(RoapMessage(.ok, seq: 2))])
    }

    @Test func serverOffersAreAnsweredWithTheirNumber() {
        var roap = Roap()
        #expect(roap.receive(RoapMessage(.offer, seq: 5, sdp: "remote")) == [.createAnswer("remote")])
        #expect(roap.answered("mine") == [.send(RoapMessage(.answer, seq: 5, sdp: "mine"))])
        #expect(!roap.settled)
        #expect(roap.receive(RoapMessage(.ok, seq: 5)) == [])
        #expect(roap.settled)
        #expect(roap.receive(RoapMessage(.offer, seq: 4, sdp: "old")) == [.send(RoapMessage(.error, seq: 4, error: "OUT_OF_ORDER"))])
        var request = RoapMessage(.offerRequest, seq: 6)
        request.headers = ["x-cisco-turn-url=turn:a", "x-cisco-turn-username=u", "x-cisco-turn-password=a=b"]
        let relay = CallRelay(urls: ["turn:a"], username: "u", password: "a=b")
        #expect(roap.receive(request) == [.createOffer(restart: true, relay: relay)])
        #expect(roap.offered("sdp") == [.send(RoapMessage(.offerResponse, seq: 6, sdp: "sdp"))])
    }

    @Test func conflictsAndRetries() {
        var roap = Roap()
        _ = roap.negotiate(restart: true)
        _ = roap.offered("sdp")
        #expect(roap.receive(RoapMessage(.offer, seq: 1, sdp: "x")) == [.send(RoapMessage(.error, seq: 1, error: "DOUBLECONFLICT"))])
        for seq in 1...2 {
            #expect(roap.receive(RoapMessage(.error, seq: seq, error: "RETRY")) == [.createOffer(restart: true, relay: nil)])
            _ = roap.offered("sdp")
        }
        #expect(roap.receive(RoapMessage(.error, seq: 3, error: "RETRY")) == [])
        #expect(roap.failed)
        #expect(roap.settled)
        _ = roap.negotiate()
        #expect(!roap.failed)
    }

    @Test func messagesKeepTheWireFormat() throws {
        let json = RoapMessage(.offer, seq: 1, sdp: "v=0").json
        #expect(json == ["messageType": "OFFER", "version": "2", "seq": 1, "sdps": ["v=0"], "tieBreaker": 4_294_967_294,
                         "headers": ["includeAnswerInHttpResponse", "noOkInTransaction"]])
        #expect(RoapMessage(json) == RoapMessage(.offer, seq: 1, sdp: "v=0"))
        #expect(RoapMessage.relayRequest.json == ["messageType": "TURN_DISCOVERY_REQUEST", "version": "2", "seq": 0,
                                                  "headers": ["includeAnswerInHttpResponse", "noOkInTransaction"]])
    }
}

struct LocusTests {
    @Test func onlyCallsThatAlertMayRing() {
        func rings(_ json: JSON) -> Bool { Locus(json).startsRinging }
        func incoming(me: String = "IDLE", peer: String? = "JOINED", type: String = "CALL", alert: String? = "FULL",
                      creator: Bool = false, state: String = "ACTIVE") -> JSON {
            CallServer.locus(me: me, peer: peer, type: type, alert: alert, creator: creator, state: state)
        }
        #expect(rings(incoming()))
        #expect(rings(incoming(me: "NOTIFIED", type: "MEETING")))
        #expect(!rings(incoming(alert: nil)))
        #expect(!rings(incoming(alert: "NONE")))
        #expect(!rings(incoming(state: "INACTIVE")))
        #expect(!rings(incoming(creator: true)))
        #expect(!rings(incoming(peer: "LEFT")))
        for state in ["JOINED", "DECLINED", "LEFT"] { #expect(!rings(incoming(me: state))) }
        #expect(Locus(incoming()).callerName == "Elena")
        // The alert can be withdrawn once it was acknowledged.
        #expect(Locus(incoming(alert: "NONE")).keepsRinging)
    }

    @Test func phasesFollowThePeer() {
        func phase(_ peer: String?, me: String = "JOINED", direct: Bool = true, state: String = "ACTIVE") -> CallPhase {
            Locus(CallServer.locus(me: me, peer: peer, state: state)).phase(direct: direct, device: CallServer.device)
        }
        #expect(phase("IDLE") == .calling)
        #expect(phase("NOTIFIED") == .ringing)
        #expect(phase("JOINED") == .connected)
        #expect(phase("DECLINED") == .ended("Elena declined the call"))
        #expect(phase("LEFT") == .ended("Call ended"))
        #expect(phase("LEFT", direct: false) == .connected)
        #expect(phase("JOINED", state: "INACTIVE") == .ended("Call ended"))
        #expect(phase("JOINED", me: "LEFT", direct: false) == .ended("You’re no longer in the call"))
        var lobby = CallServer.locus(me: "IDLE")
        var own = lobby["self"]
        own["devices"] = [["url": .string(CallServer.device.absoluteString), "intent": ["type": "WAIT"]]]
        lobby["self"] = own
        #expect(Locus(lobby).phase(direct: false, device: CallServer.device) == .lobby)
    }

    @Test func theOnlyPartnerMayBeAPhone() {
        var json = CallServer.locus(me: "IDLE", peer: "JOINED", type: "SIP_BRIDGE", alert: "FULL", creator: false)
        var people = json.participants.array
        people[1]["type"] = "SIP"
        json["participants"] = .array(people)
        #expect(Locus(json).isOneToOne)
        #expect(Locus(json).callerName == "Elena")
        json["participants"] = .array(people + [["identity": "room", "type": "RESOURCE_ROOM"]])
        #expect(Locus(json).others.isEmpty)
    }

    @Test func callEventsAreHints() throws {
        func signal(_ json: String) throws -> CallSignal? {
            try JSONDecoder().decode(MercuryClient.Frame.self, from: Data(json.utf8)).signal
        }
        let url = CallServer.call
        #expect(try signal(#"{"data":{"eventType":"locus.difference","locusUrl":"\#(url)","locus":{}}}"#) == .changed(url, elements: []))
        #expect(try signal(#"{"data":{"eventType":"locus.participant_joined","locus":{"url":"\#(url)"}}}"#) == .changed(url, elements: []))
        #expect(try signal(#"{"data":{"eventType":"conversation.activity","locusUrl":"\#(url)"}}"#) == nil)
        #expect(try signal(#"{"data":{"eventType":"locus.message.roap","correlationId":"c","message":{"messageType":"OK","seq":3,"version":"2"}}}"#)
            == .roap(RoapMessage(.ok, seq: 3), correlation: "c"))
        let state = try signal("""
            {"data":{"eventType":"locus.state_message","stateElementsMessage":{"locusUrl":"\(url)","locusStateElements":[
              {"htMeta":{"elementId":{"type":"self","id":1,"version":1}},"data":{"id":"me","state":"IDLE","alertType":{"action":"FULL"}}},
              {"htMeta":{"elementId":{"type":"fullstate","id":2,"version":1}},"data":{"state":"ACTIVE","type":"CALL"}}]}}}
            """)
        guard case .changed(url, let elements) = state else { Issue.record("No state"); return }
        let locus = Locus(url: url, elements: elements, over: nil)
        #expect(locus.isComplete)
        #expect(locus.startsRinging)
    }

    @Test func requestBodies() throws {
        let device = CallServer.device
        let leg = LocusClient.Leg(call: CallServer.call, device: device, correlation: "c", mediaId: "m", audioMuted: true, videoMuted: false)
        let join = LocusClient.joinBody(device: device, correlation: "c", roap: .relayRequest)
        #expect(join.device == ["deviceType": "DESKTOP", "url": .string(device.absoluteString)])
        #expect(join.clientMediaPreferences == ["ipver": 0, "preferTranscoding": true])
        #expect(join.fields["usingResource"] == .null)
        let sdp = try #require(join.localMedias.array.first?.localSdp.string)
        #expect(try JSON(Data(sdp.utf8)) == ["roapMessage": RoapMessage.relayRequest.json])

        let offer = LocusClient.mediaBody(leg, roap: RoapMessage(.offer, seq: 1, sdp: "s"), sequence: ["since": "1"])
        #expect(offer.fields["sequence"] == nil)
        #expect(offer.clientMediaPreferences != .null)
        let mute = LocusClient.mediaBody(leg, roap: nil, sequence: ["since": "1"])
        #expect(mute.sequence == ["since": "1"])
        #expect(mute.respOnlySdp == true)
        #expect(mute.localMedias == [["mediaId": "m", "localSdp": #"{"audioMuted":true,"videoMuted":false}"#]])

        let me = CallServer.call.appending(path: "participant/me")
        let floor = LocusClient.floorBody(granted: true, me: me, device: device).floor
        #expect(floor.disposition == "GRANTED")
        #expect(floor.beneficiary.devices == [LocusClient.device(device)])
        #expect(LocusClient.floorBody(granted: false, me: me, device: device) == ["floor": ["disposition": "RELEASED"]])
        #expect(LocusClient.callId(me) == "11111111-2222-3333-4444-555555555555")
    }
}

@MainActor
@Suite(.serialized)
struct NativeCallTests {
    private let store: AppStore
    private let client: LocusClient
    private let engine = FakeEngine()

    init() throws {
        CallServer.reset()
        let api = WebexAPI(token: "test", session: CallServer.session())
        client = api.calls
        store = try AppStore(backend: api)
        store.spaces = [Space(id: "r1", title: "Elena Novak", kind: .direct)]
    }

    private func until(_ comment: Comment, _ done: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done(), .now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(done(), comment)
    }

    private func start(_ target: CallTarget, video: Bool = false) throws -> Task<Void, Never> {
        store.open(CallSession(title: "Elena", kind: .audio, transport: .native(target), isVideoOn: video))
        let updates = store.observeCalls(of: client)
        store.attach(engine, to: try #require(store.activeCall?.id))
        return updates
    }

    private func media(_ event: CallMediaEvent) throws { store.mediaChanged(event, in: try #require(store.activeCall?.id)) }

    private func sendUpdate(_ body: (inout JSON) -> Void) async {
        CallServer.update(body)
        await client.receive(.changed(CallServer.call, elements: []))
    }

    private func setPeer(_ state: String) async {
        await sendUpdate { locus in
            var people = locus.participants.array
            people[1]["state"] = .string(state)
            locus["participants"] = .array(people)
        }
    }

    @Test func callingAPersonRingsConnectsAndEnds() async throws {
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("rings") { store.activeCall?.phase == .ringing }
        await until("negotiates") { engine.log == ["capture", "connect", "offer", "accept"] }
        #expect(engine.relay == CallRelay(urls: ["turns:turn.example.org:443?transport=tcp"], username: "user", password: "secret"))
        #expect(CallServer.roap == ["TURN_DISCOVERY_REQUEST", "OFFER"])
        let join = try #require(CallServer.requests.first { $0.method == "POST" })
        #expect(join.path.hasSuffix("/loci/call"))
        #expect(join.body.invitee == ["address": "elena@example.org"])
        let offer = try #require(CallServer.requests.first { $0.path.hasSuffix("/participant/me/media") })
        #expect(offer.headers["X-Cisco-Part-Route-Token"] == "route")
        #expect(offer.local.audioMuted == false)
        #expect(offer.local.videoMuted == true)
        #expect(store.activeCall?.connectedAt == nil)

        await setPeer("JOINED")
        await until("waits for media") { store.activeCall?.phase == .connecting }
        try media(.connected)
        #expect(store.activeCall?.phase == .connected)
        #expect(store.activeCall?.connectedAt != nil)
        #expect(store.activeCall?.participants.map(\.name) == ["Hannes", "Elena"])

        store.toggleMute()
        await until("sends the mute state") { CallServer.requests.last?.local.audioMuted == true }
        #expect(engine.log.last == "mute")

        await setPeer("LEFT")
        await until("ends") { store.activeCall?.phase == .ended("Call ended") }
        await until("leaves") { CallServer.requests.contains { $0.path.hasSuffix("/participant/me/leave") } }
        #expect(engine.log.last == "close")
        #expect(store.recentCalls.map(\.direction) == [.outgoing])
        #expect(store.canStartCall)
    }

    @Test func unansweredAndDeclinedCalls() async throws {
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("rings") { store.activeCall?.phase == .ringing }
        await setPeer("DECLINED")
        await until("declined") { store.activeCall?.phase == .ended("Elena declined the call") }
        #expect(store.recentCalls.first?.duration == 0)
    }

    @Test func deniedMicrophoneRingsNobody() async throws {
        engine.captureError = .microphoneDenied
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("fails") { store.activeCall?.phase.isOver == true }
        #expect(store.activeCall?.phase.label.contains("Privacy & Security › Microphone") == true)
        #expect(!CallServer.requests.contains { $0.method == "POST" })
    }

    @Test func hangingUpWhileConnectingStillLeaves() async throws {
        CallServer.change { $0.hangs = true }
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("joins") { CallServer.requests.contains { $0.method == "POST" } }
        store.endCall()
        #expect(store.activeCall == nil)
        await until("leaves") { CallServer.requests.contains { $0.path.hasSuffix("/participant/me/leave") } }
        #expect(!engine.log.contains("offer"))
    }

    @Test func spacesAndRelayOverTheSocket() async throws {
        CallServer.change {
            $0.locus = CallServer.locus(peer: nil)
            $0.relayOverSocket = true
        }
        let updates = try start(.space("r1"))
        defer { updates.cancel() }
        await until("joins") { CallServer.requests.contains { $0.path.hasSuffix("/loci/call") } }
        let meeting = try #require(CallServer.requests.first { $0.path.hasSuffix("/spaceInstant") })
        #expect(meeting.body.invitees.array.first?.email.string == "me@example.org")
        let join = try #require(CallServer.requests.first { $0.path.hasSuffix("/loci/call") })
        #expect(join.body.invitee.address.string == "https://example.webex.com/join")
        #expect(join.body.permissionToken.string == "permission")
        var relay = RoapMessage(.relayResponse, seq: 0)
        relay.headers = ["x-cisco-turn-url=turn:a", "x-cisco-turn-username=u", "x-cisco-turn-password=p"]
        await client.receive(.roap(relay, correlation: try #require(join.body.correlationId.string)))
        await until("negotiates") { engine.log.last == "accept" }
        #expect(CallServer.roap == ["TURN_DISCOVERY_REQUEST", "OK", "OFFER"])
        try media(.connected)
        #expect(store.activeCall?.phase == .connected)
        #expect(store.activeCall?.participants.count == 1)
    }

    @Test func sharingNegotiatesBeforeTakingTheFloor() async throws {
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await setPeer("JOINED")
        await until("negotiates") { engine.log.last == "accept" }
        try media(.connected)
        await until("connects") { store.activeCall?.phase == .connected }
        try await Task.sleep(for: .milliseconds(50))
        store.toggleScreenShare()
        await until("takes the floor") { CallServer.requests.contains { $0.body.floor.disposition == "GRANTED" } }
        #expect(store.activeCall?.isScreenSharing == true)
        #expect(engine.log.suffix(3) == ["share", "offer", "accept"])
        let floor = try #require(CallServer.requests.firstIndex { $0.body.floor.disposition == "GRANTED" })
        let offer = try #require(CallServer.requests.lastIndex { $0.local.roapMessage.seq == 2 })
        #expect(offer < floor)

        await sendUpdate { locus in
            var share = locus.mediaShares.array[0]
            share["floor"] = ["disposition": "GRANTED", "beneficiary": ["id": "peer"]]
            locus["mediaShares"] = [share]
        }
        await until("gives way") { store.activeCall?.isScreenSharing == false && engine.log.contains("show") }
        await until("stops sending") { CallServer.requests.contains { $0.local.roapMessage.seq == 3 } }
        #expect(!CallServer.requests.contains { $0.body.floor.disposition == "RELEASED" })
    }

    @Test func lostMediaRestartsOnce() async throws {
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await setPeer("JOINED")
        await until("negotiates") { engine.log.last == "accept" }
        try media(.connected)
        try await Task.sleep(for: .milliseconds(50))
        try media(.failed)
        #expect(store.activeCall?.phase == .reconnecting)
        await until("restarts") { engine.log.contains("restart") }
        try media(.failed)
        await until("gives up") { store.activeCall?.phase == .failed("The connection to the call was lost.") }
    }

    @Test func rejectedMeetingsOpenTheirPage() async throws {
        CallServer.change { $0.rejectsJoin = true }
        let page = try #require(URL(string: "https://example.webex.com/m/1"))
        let updates = try start(.meeting(address: "1@example.webex.com", page: page))
        defer { updates.cancel() }
        await until("falls back") { store.activeCall?.webLink == page }
        #expect(store.activeCall?.phase == .connected)
        #expect(store.recentCalls.isEmpty)
    }

    @Test func incomingCallsRingOnceAndStopWhenAnsweredElsewhere() async throws {
        var rings: [String?] = []
        store.onRing = { rings.append($0?.title) }
        CallServer.change { $0.locus = CallServer.locus(me: "IDLE", peer: "JOINED", alert: "FULL", creator: false) }
        let updates = store.observeCalls(of: client)
        defer { updates.cancel() }
        await client.receive(.connected)
        await until("rings") { store.incomingCall != nil }
        #expect(store.incomingCall?.title == "Elena")
        #expect(store.incomingCall?.spaceId == "r1")
        await until("acknowledges") { CallServer.requests.contains { $0.path.hasSuffix("/participant/alert") } }
        await sendUpdate { locus in
            var own = locus["self"]
            own["state"] = "JOINED"
            locus["self"] = own
        }
        await until("stops") { store.incomingCall == nil }
        #expect(rings == ["Elena", nil])
        #expect(store.recentCalls.isEmpty)

        await sendUpdate { $0 = CallServer.locus(me: "IDLE", peer: "JOINED", alert: "FULL", creator: false) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.incomingCall == nil)

        await sendUpdate { $0 = CallServer.locus(me: "IDLE", peer: "JOINED", alert: "FULL", creator: false, started: "later") }
        await until("rings for the next call") { store.incomingCall != nil }
        await setPeer("LEFT")
        await until("is missed") { store.recentCalls.first?.direction == .missed }
    }

    @Test func answeringAndDeclining() async throws {
        CallServer.change { $0.locus = CallServer.locus(me: "IDLE", peer: "JOINED", alert: "FULL", creator: false) }
        let updates = store.observeCalls(of: client)
        defer { updates.cancel() }
        await client.receive(.connected)
        await until("rings") { store.incomingCall != nil }
        store.acceptIncomingCall(video: true)
        CallServer.change { $0.joined = CallServer.locus(peer: "JOINED", creator: false) }
        store.attach(engine, to: try #require(store.activeCall?.id))
        await until("negotiates") { engine.log.last == "accept" }
        try media(.connected)
        #expect(store.activeCall?.phase == .connected)
        #expect(CallServer.requests.first { $0.method == "POST" }?.path == CallServer.call.path + "/participant")
        store.endCall()
        #expect(store.recentCalls.map(\.direction) == [.incoming])

        await sendUpdate { $0 = CallServer.locus(me: "IDLE", peer: "JOINED", alert: "FULL", creator: false, started: "later") }
        await until("rings again") { store.incomingCall != nil }
        store.declineIncomingCall()
        await until("declines") { CallServer.requests.contains { $0.path.hasSuffix("/participant/decline") } }
        #expect(store.recentCalls.map(\.direction) == [.declined, .incoming])
    }

    @Test func hostMuteIsFollowedAndLifted() async throws {
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await setPeer("JOINED")
        await until("negotiates") { engine.log.last == "accept" }
        await sendUpdate { locus in
            var own = locus["self"]
            own["controls"] = ["audio": ["muted": true]]
            locus["self"] = own
        }
        await until("mutes") { store.activeCall?.isMuted == true }
        store.toggleMute()
        await until("asks to speak") {
            CallServer.requests.contains { $0.method == "PATCH" && $0.body == ["audio": ["muted": false]] }
        }
    }

    private func request(_ suffix: String, _ method: String = "PUT") -> Bool {
        CallServer.requests.contains { $0.method == method && $0.path.hasSuffix(suffix) }
    }

    private func ring() async -> Task<Void, Never> {
        CallServer.change { $0.locus = CallServer.locus(me: "IDLE", peer: "JOINED", alert: "FULL", creator: false) }
        let updates = store.observeCalls(of: client)
        await client.receive(.connected)
        await until("rings") { store.incomingCall != nil }
        return updates
    }

    private func answer() throws {
        store.acceptIncomingCall(video: false)
        store.attach(engine, to: try #require(store.activeCall?.id))
    }

    @Test func hangingUpDuringRegistrationRingsNobody() async throws {
        CallServer.change { $0.slowRegistration = true }
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("captures") { engine.log.contains("capture") }
        try await Task.sleep(for: .milliseconds(50))
        store.endCall()
        await store.leaveBeforeQuitting()
        #expect(!CallServer.requests.contains { $0.method == "POST" })
    }

    @Test func quittingWaitsForAPendingLeave() async throws {
        CallServer.change { $0.hangs = true }
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("joins") { request("/loci/call", "POST") }
        store.endCall()
        #expect(store.needsToLeaveCall)
        await store.leaveBeforeQuitting()
        #expect(request("/participant/me/leave"))
        #expect(!store.needsToLeaveCall)
    }

    @Test func callsWithALostOrPartialJoinReplyAreLeft() async throws {
        CallServer.change { $0.losesJoin = true }
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("fails") { store.activeCall?.phase.isOver == true }
        await until("leaves") { request("/participant/me/leave") }

        store.endCall()
        CallServer.reset()
        CallServer.change {
            $0.failingReads = 1
            $0.joinReply = ["locus": ["url": .string(CallServer.call.absoluteString), "self": ["id": "me"]]]
        }
        try start(.person("elena@example.org")).cancel()
        await until("fails again") { store.activeCall?.phase.isOver == true }
        await until("leaves again") { request("/participant/me/leave") }
    }

    @Test func failedReadsAreRepeated() async throws {
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("negotiates") { engine.log.last == "accept" }
        CallServer.change { $0.failingReads = 1 }
        await setPeer("DECLINED")
        await until("notices the end") { store.activeCall?.phase == .ended("Elena declined the call") }
    }

    @Test func lobbyAdmissionKeepsTheMediaId() async throws {
        CallServer.update { locus in
            var own = locus["self"]
            own["state"] = "IDLE"
            own["devices"] = [["url": .string(CallServer.device.absoluteString), "intent": ["type": "WAIT"]]]
            locus["self"] = own
        }
        CallServer.change { $0.joinReply = ["locus": $0.locus] }
        let updates = try start(.meeting(address: "1@example.webex.com", page: nil))
        defer { updates.cancel() }
        await until("waits") { store.activeCall?.phase == .lobby }
        await sendUpdate { $0 = CallServer.locus(type: "MEETING") }
        await until("negotiates") { engine.log.last == "accept" }
        let offer = try #require(CallServer.requests.first { $0.local.roapMessage.messageType == "OFFER" })
        #expect(offer.body.localMedias.array.first?.mediaId == "media")
    }

    @Test func muteOnEntryIsShown() async throws {
        CallServer.update { locus in
            var own = locus["self"]
            own["controls"] = ["audio": ["muted": true]]
            locus["self"] = own
        }
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("mutes") { store.activeCall?.isMuted == true && engine.log.contains("mute") }
        #expect(store.activeCall?.notice == "The host muted you.")
    }

    @Test func stoppingAShareEndsTheCaptureAtOnce() async throws {
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await setPeer("JOINED")
        await until("negotiates") { engine.log.last == "accept" }
        try media(.connected)
        try await Task.sleep(for: .milliseconds(50))
        CallServer.change { $0.answer = { _ in try await Task.sleep(for: .milliseconds(400)); return CallServer.sdp } }
        store.toggleScreenShare()
        await until("offers") { engine.log.suffix(2) == ["share", "offer"] }
        store.toggleScreenShare()
        await until("stops") { engine.log.last == "unshare" }
        #expect(engine.log.filter { $0 == "accept" }.count == 1)

        store.toggleScreenShare()
        await until("takes the floor") { CallServer.requests.contains { $0.body.floor.disposition == "GRANTED" } }
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.activeCall?.isScreenSharing == true)
        await sendUpdate { locus in
            var share = locus.mediaShares.array[0]
            share["floor"] = ["disposition": "RELEASED"]
            locus["mediaShares"] = [share]
        }
        await until("follows the host") { store.activeCall?.isScreenSharing == false }
        #expect(store.activeCall?.notice == "Your screen share was stopped.")
        #expect(!CallServer.requests.contains { $0.body.floor.disposition == "RELEASED" })
    }

    @Test func failedMeetingMediaOpensThePage() async throws {
        engine.offerError = .unavailable("no codec")
        let page = try #require(URL(string: "https://example.webex.com/m/1"))
        let updates = try start(.meeting(address: "1@example.webex.com", page: page))
        defer { updates.cancel() }
        await until("falls back") { store.activeCall?.webLink == page }
        await until("leaves") { request("/participant/me/leave") }
    }

    @Test func answeringACallThatIsOverDoesNotStartANewOne() async throws {
        let updates = await ring()
        defer { updates.cancel() }
        CallServer.update { $0["fullState"] = ["state": "INACTIVE", "type": "CALL"] }
        try answer()
        await until("ends") { store.activeCall?.phase == .ended("Call ended") }
        #expect(!CallServer.requests.contains { $0.method == "POST" })
        #expect(store.recentCalls.map(\.direction) == [.missed])
    }

    @Test func aCallThatCouldNotBeAnsweredRingsAgain() async throws {
        let updates = await ring()
        defer { updates.cancel() }
        engine.captureError = .microphoneDenied
        try answer()
        await until("fails") { store.activeCall?.phase.isOver == true }
        await until("rings again") { store.incomingCall != nil }
        #expect(store.recentCalls.isEmpty)
        #expect(store.incomingCall?.id != store.activeCall?.id)
        #expect(!request("/participant/decline"))
        engine.captureError = nil
        engine.captureDelay = .milliseconds(300)
        try answer()
        store.endCall()
        await until("declines") { request("/participant/decline") }
        #expect(store.recentCalls.map(\.direction) == [.declined])
    }

    @Test func aSecondCallerWaitsForTheFirstCallToEnd() async throws {
        let updates = try start(.person("elena@example.org"))
        defer { updates.cancel() }
        await until("rings") { store.activeCall?.phase == .ringing }
        let url = try #require(URL(string: "\(CallServer.host)/loci/99999999-2222-3333-4444-555555555555"))
        func call(_ peer: String) -> JSON {
            var json = CallServer.locus(me: "IDLE", peer: peer, alert: "FULL", creator: false)
            json["url"] = .string(url.absoluteString)
            json["conversationUrl"] = nil
            json["sequence"] = nil
            return json
        }
        CallServer.change { $0.otherCalls[url.path] = call("JOINED") }
        await client.receive(.changed(url, elements: []))
        await until("mentions the caller") { store.activeCall?.notice == "Elena is calling." }
        #expect(store.incomingCall == nil)
        await setPeer("DECLINED")
        await until("offers the waiting call") { store.incomingCall?.address == url }
        CallServer.change { $0.otherCalls[url.path] = call("LEFT") }
        await client.receive(.changed(url, elements: []))
        await until("is missed") { store.recentCalls.first?.direction == .missed }
    }
}
