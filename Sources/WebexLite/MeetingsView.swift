import SwiftUI
import WebexCore

struct MeetingsView: View {
    let store: AppStore
    var space: Space?
    @Environment(Panels.self) private var panels
    @State private var date = Date.now
    @State private var list = true
    @State private var deleting: Meeting?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                if space == nil { Text("Meetings").font(.title.bold()) }
                Spacer()
                Button("Start", systemImage: "video.fill") {
                    Task {
                        if let space { await store.startCall(in: space, video: true) }
                        else {
                            let plan = MeetingPlan(title: "Instant meeting", start: .now.addingTimeInterval(10), durationMinutes: 30)
                            await store.createMeeting(plan, joinImmediately: true)
                        }
                    }
                }
                .buttonStyle(.borderedProminent).tint(.webexGreen).disabled(!store.canStartCall)
                Button("Join", systemImage: "arrow.right.circle") { panels.sheet = .join }
                    .disabled(!store.canStartCall)
                Button("Schedule", systemImage: "calendar.badge.plus") { panels.sheet = .schedule(space?.id) }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            HStack {
                if list {
                    Text("Upcoming").font(.headline)
                } else {
                    IconButton("Previous day", "chevron.left") { move(-1) }
                    DatePicker("Day", selection: $date, displayedComponents: .date).labelsHidden()
                    IconButton("Next day", "chevron.right") { move(1) }
                    Button("Today") { date = .now }.buttonStyle(.borderless)
                }
                Spacer()
                Button("Day") { list = false }.buttonStyle(PillStyle(selected: !list))
                Button("List") { list = true }.buttonStyle(PillStyle(selected: list))
            }
            TimelineView(.everyMinute) { context in
                let visible = store.meetings.filter {
                    let matches = space == nil || $0.roomId == space?.id
                    return matches && (list ? $0.end > context.date && $0.state != .ended : Calendar.current.isDate($0.start, inSameDayAs: date))
                }
                if visible.isEmpty {
                    ContentUnavailableView("No meetings", systemImage: "calendar")
                } else {
                    let days = Dictionary(grouping: visible) { Calendar.current.startOfDay(for: $0.start) }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(days.keys.sorted(), id: \.self) { day in
                                Text(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                                    .font(.headline).padding(.vertical, 12)
                                ForEach(days[day] ?? []) { meeting in
                                    Divider()
                                    row(meeting, now: context.date)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(22)
        .alert("Delete meeting?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { meeting in
            Button("Delete", role: .destructive) { Task { await store.deleteMeeting(meeting) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.title) }
    }

    private func move(_ offset: Int) {
        date = Calendar.current.date(byAdding: .day, value: offset, to: date) ?? date
    }

    private func row(_ meeting: Meeting, now: Date) -> some View {
        let ended = meeting.state == .ended || meeting.end < now
        let live = !ended && (meeting.state == .inProgress || meeting.start <= now)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(meeting.start, style: .time)
                Text(meeting.end, style: .time).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .frame(width: 76, alignment: .leading)
            Capsule().fill(live ? Color.webexGreen : .webexBlue).frame(width: 3, height: 45)
            VStack(alignment: .leading, spacing: 4) {
                Text(meeting.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                Text([meeting.hostName, meeting.meetingNumber].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let link = meeting.webLink?.absoluteString ?? meeting.sipAddress.map({ "sip:\($0)" }) {
                IconButton("Copy join link", "doc.on.doc") { copyToClipboard(link) }
            }
            IconButton("Join with audio", "phone") { Task { await store.joinMeeting(meeting, video: false) } }
                .disabled(ended || !store.canStartCall)
            Button("Join") { Task { await store.joinMeeting(meeting, video: true) } }
                .buttonStyle(.borderedProminent).tint(live ? .webexGreen : .webexBlue)
                .buttonBorderShape(.capsule).disabled(ended || !store.canStartCall)
            Menu {
                if let room = store.spaces.first(where: { $0.id == meeting.roomId }) {
                    Button("Message \(room.title)") { Task { await store.selectSpace(room) } }
                }
                Button("Delete meeting…", role: .destructive) { deleting = meeting }
            } label: { Image(systemName: "ellipsis").frame(width: 24) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.vertical, 13)
    }
}

struct NewMeetingSheet: View {
    let store: AppStore
    let roomId: String?
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var start = Date.now.addingTimeInterval(900)
    @State private var duration = 30
    @State private var invitees = ""
    @State private var saving = false
    @State private var joinNow = false

    private var emails: [String] {
        invitees.split { $0 == "," || $0.isWhitespace }.map(String.init)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Schedule a meeting").font(.title2.bold())
            TextField("Meeting title", text: $title)
            if let room = store.spaces.first(where: { $0.id == roomId }) {
                Label(room.kind == .direct ? "Invite \(room.title)" : "Invite everyone in \(room.title)", systemImage: "person.2")
                    .onAppear { title = room.title }
            } else {
                TextField("Invitees’ email addresses (optional)", text: $invitees)
            }
            DatePicker("Start", selection: $start).disabled(joinNow)
            Picker("Duration", selection: $duration) {
                ForEach([15, 30, 45, 60, 90], id: \.self) { Text("\($0) min") }
            }
            .pickerStyle(.segmented)
            Toggle("Start and join now", isOn: $joinNow).disabled(!store.canStartCall)
            if let error = store.errorBanner { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(joinNow ? "Start" : "Schedule") {
                    saving = true
                    Task {
                        let plan = MeetingPlan(title: title, start: joinNow ? .now.addingTimeInterval(10) : start,
                                               durationMinutes: duration, roomId: roomId, invitees: emails)
                        if await store.createMeeting(plan, joinImmediately: joinNow) { dismiss() }
                        saving = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmed.isEmpty || !emails.allSatisfy(\.isEmail) || (!joinNow && start <= .now))
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(saving)
        .padding(24)
        .frame(width: 460)
    }
}

struct JoinMeetingSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    var body: some View {
        let url = URL(string: input.trimmed)
        let number = input.filter { !$0.isWhitespace }
        let meeting = store.meetings.first {
            !number.isEmpty && $0.meetingNumber?.filter(\.isNumber) == number
        }
        VStack(alignment: .leading, spacing: 16) {
            Text("Join a meeting").font(.title2.bold())
            TextField("Webex link or scheduled meeting number", text: $input).textFieldStyle(.roundedBorder)
            if let meeting { Text(meeting.title).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Join") {
                    if let meeting { Task { await store.joinMeeting(meeting, video: true) } }
                    else if let url { store.joinLink(url) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!store.canStartCall || (meeting == nil && url?.isWebexMeeting != true))
            }
        }
        .padding(24).frame(width: 420)
    }
}
