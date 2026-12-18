import Foundation

/// A call or meeting as the Webex call service describes it.
struct Locus: Equatable, Sendable {
    let json: JSON

    init(_ json: JSON) { self.json = json }

    /// Merges partial updates into the previous call state.
    init(url: URL, elements: [JSON], over previous: Locus?) {
        var json = previous?.json ?? ["url": .string(url.absoluteString)]
        for element in elements where element["data"] != .null {
            let data = element["data"]
            func merge(_ list: String) {
                json[list] = .array(json[list].array.filter { $0["url"] != data["url"] } + [data])
            }
            switch element.htMeta.elementId.type.string?.lowercased() {
            case "self": json["self"] = data
            case "fullstate": json["fullState"] = data
            case "info": json["info"] = data
            case "participant": merge("participants")
            case "mediashare": merge("mediaShares")
            case "locus":
                for (key, value) in data.fields where json[key] == .null { json[key] = value }
                if data.sequence != .null { json["sequence"] = data.sequence }
            default: break
            }
        }
        self.json = json
    }

    var url: URL? { json["url"].url }
    var me: JSON { json["self"] }
    var isComplete: Bool { url != nil && me != .null && json.fullState != .null }
    var isActive: Bool { json.fullState.state.string.map { $0 != "INACTIVE" } ?? false }

    /// Grows with every change, so late replies can be recognized.
    var revision: Int? {
        (json.sequence.entries.array + [json.sequence.rangeEnd]).compactMap(\.int).max()
    }

    /// A space reuses its address for every call, so one call needs its start time too.
    var callKey: String { "\(url?.absoluteString ?? "")#\(json.fullState.lastActive.string ?? "")" }
    var spaceId: String? { json.conversationUrl.url?.lastPathComponent }

    var others: [JSON] {
        let people = json.participants.array
        return people.filter {
            // With only two, the other one counts even if it’s a phone or a room system.
            $0.identity != me.identity
                && (people.count <= 2 || $0.removed.bool != true && ($0.type.string ?? "USER") == "USER")
        }
    }

    var isOneToOne: Bool {
        ["CALL", "SIP_BRIDGE"].contains(json.fullState.type.string) && others.count == 1
    }

    var caller: JSON {
        others.first { $0.isCreator.bool == true } ?? others.first { $0.state == "JOINED" } ?? .null
    }

    var callerName: String? { caller.person.name.string ?? json.host.name.string }

    // MARK: Incoming

    /// Ring only on an explicit alert.
    var startsRinging: Bool {
        guard let alert = me.alertType.action.string, alert != "NONE" else { return false }
        return keepsRinging
    }

    var keepsRinging: Bool {
        guard isActive, me.isCreator.bool != true, !answeredElsewhere, me.state != "LEFT" else { return false }
        return !isOneToOne || !["LEFT", "DECLINED"].contains(others.first?.state.string)
    }

    var answeredElsewhere: Bool { me.state == "JOINED" || me.state == "DECLINED" }

    // MARK: Joined

    func isInLobby(device: URL) -> Bool {
        me.state == "IDLE" && me.devices.array.contains { $0["url"].url == device && $0.intent.type == "WAIT" }
    }

    func phase(direct: Bool, device: URL) -> CallPhase {
        guard isActive else { return .ended("Call ended") }
        if me.state == "LEFT" || me.state == "DECLINED" { return .ended("You’re no longer in the call") }
        if isInLobby(device: device) { return .lobby }
        guard direct else { return .connected }
        guard let peer = others.first else { return .calling }
        let name = peer.person.name.string ?? "The other person"
        return switch peer.state.string {
        case "JOINED": .connected
        case "NOTIFIED": .ringing
        case "DECLINED": .ended("\(name) declined the call")
        case "LEFT": .ended("Call ended")
        default: .calling
        }
    }

    var content: JSON { json.mediaShares.array.first { $0.name == "content" } ?? .null }
    private var floor: JSON { content.floor.disposition == "GRANTED" ? content.floor.beneficiary : .null }
    var sharer: String? { floor.id.string }

    /// One person can share from another of their devices.
    func isSharedByMe(device: URL) -> Bool {
        sharer != nil && sharer == me.id.string && floor.deviceUrl.url.map { $0 == device } ?? true
    }

    func isSharedByOthers(device: URL) -> Bool { sharer != nil && !isSharedByMe(device: device) }

    var isMutedByHost: Bool { me.controls.audio.muted.bool ?? false }
    var isHandRaised: Bool { me.controls.hand.raised.bool ?? false }

    var participants: [CallParticipant] {
        json.participants.array.filter { $0.state == "JOINED" && $0.removed.bool != true }.map { person in
            let id = person.id.string ?? person["url"].string ?? ""
            func sends(_ medium: String) -> Bool {
                person.controls[medium].muted.bool != true
                    && !["RECVONLY", "INACTIVE"].contains(person.status["\(medium)Status"].string)
            }
            return CallParticipant(
                id: id, name: person.person.name.string ?? "Guest", isSelf: person.identity == me.identity,
                isMuted: !sends("audio"), isVideoOn: sends("video"), isScreenSharing: id == sharer,
                isHandRaised: person.controls.hand.raised.bool ?? false
            )
        }
    }
}
