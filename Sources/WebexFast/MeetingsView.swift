import SwiftUI
import WebexCore

struct MeetingsView: View {
    let store: AppStore
    var space: Space?
    @Environment(Panels.self) private var panels
    @State private var date = Date.now
    @State private var list = true
    @State private var deleting: Meeting?
    @State private var highlighted: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                if space == nil { Text("Meetings").font(.title.bold()) }
                Spacer()
                Button("Start", systemImage: "video.fill") {
                    Task {
                        if let space { await store.startCall(in: space, video: true) }
                        else {
                            let plan = MeetingPlan(title: "Instant meeting", start: .now.addingTimeInterval(60), durationMinutes: 30)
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
                    return matches && (list ? !$0.hasEnded(at: context.date) : Calendar.current.isDate($0.start, inSameDayAs: date))
                }
                if store.meetings.isEmpty && store.connectionStatus == .connecting {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if visible.isEmpty {
                    ContentUnavailableView("No meetings", systemImage: "calendar")
                } else {
                    let days = Dictionary(grouping: visible) { Calendar.current.startOfDay(for: $0.start) }
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(days.keys.sorted(), id: \.self) { day in
                                    Text(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                                        .font(.headline).padding(.vertical, 12)
                                    ForEach(days[day] ?? []) { meeting in
                                        Divider()
                                        row(meeting, now: context.date)
                                            .background(Color.webexBlue.opacity(highlighted == meeting.id ? 0.15 : 0))
                                            .id(meeting.id)
                                    }
                                }
                            }
                        }
                        .task(id: highlighted) {
                            guard let highlighted else { return }
                            reader.scrollTo(highlighted, anchor: .center)
                            try? await Task.sleep(for: .seconds(2))
                            if !Task.isCancelled { self.highlighted = nil }
                        }
                    }
                }
            }
        }
        .onChange(of: panels.meetingTarget, initial: true) { _, target in
            guard space == nil, let target else { return }
            date = target.start
            list = false
            highlighted = target.id
            panels.meetingTarget = nil
        }
        .padding(22)
        .alert("Delete meeting?", isPresented: $deleting.isPresent(), presenting: deleting) { meeting in
            Button("Delete", role: .destructive) { Task { await store.deleteMeeting(meeting) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.title) }
    }

    private func move(_ offset: Int) {
        date = Calendar.current.date(byAdding: .day, value: offset, to: date) ?? date
    }

    private func row(_ meeting: Meeting, now: Date) -> some View {
        let ended = meeting.hasEnded(at: now)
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
                if !ended && !live {
                    Button("Edit meeting…") { panels.sheet = .schedule(meeting.roomId, editing: meeting) }
                }
                Button("Delete meeting…", role: .destructive) { deleting = meeting }
            } label: { Image(systemName: "ellipsis").frame(width: 24) }
            .iconMenu()
            .help("More")
            .accessibilityLabel("More")
        }
        .padding(.vertical, 13)
    }
}

struct NewMeetingSheet: View {
    let store: AppStore
    let roomId: String?
    let editing: Meeting?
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
            Text(editing == nil ? "Schedule a meeting" : "Edit meeting").font(.title2.bold())
            TextField("Meeting title", text: $title)
            if let room = store.spaces.first(where: { $0.id == roomId }) {
                Label(room.kind == .direct ? "Invite \(room.title)" : "Invite everyone in \(room.title)", systemImage: "person.2")
            } else if editing == nil {
                TextField("Invitees’ email addresses (optional)", text: $invitees)
            }
            DatePicker("Start", selection: $start).disabled(joinNow)
            Picker("Duration", selection: $duration) {
                ForEach(Set([15, 30, 45, 60, 90, duration]).sorted(), id: \.self) { Text("\($0) min") }
            }
            .pickerStyle(.segmented)
            if editing == nil {
                Toggle("Start and join now", isOn: $joinNow).disabled(!store.canStartCall)
            }
            if let error = store.errorBanner { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing != nil ? "Save" : joinNow ? "Start" : "Schedule") {
                    saving = true
                    Task {
                        let plan = MeetingPlan(title: title, start: joinNow ? .now.addingTimeInterval(60) : start,
                                               durationMinutes: duration, roomId: roomId, invitees: emails)
                        let saved = if let editing {
                            await store.reschedule(editing, to: plan)
                        } else {
                            await store.createMeeting(plan, joinImmediately: joinNow)
                        }
                        if saved { dismiss() }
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
        .onAppear {
            if let editing {
                title = editing.title
                start = editing.start
                duration = max(1, Int(editing.end.timeIntervalSince(editing.start) / 60))
            } else {
                title = store.spaces.first { $0.id == roomId }?.title ?? ""
            }
        }
    }
}

struct JoinMeetingSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var password = ""
    @State private var attempted = false

    var body: some View {
        let url = URL(string: input.trimmed)
        let number = input.meetingDigits
        let meeting = number.flatMap { digits in store.meetings.first { $0.meetingNumber?.filter(\.isNumber) == digits } }
        VStack(alignment: .leading, spacing: 16) {
            Text("Join a meeting").font(.title2.bold())
            TextField("Webex link or meeting number", text: $input)
                .onChange(of: input) { password = ""; attempted = false }
            if let meeting {
                Text(meeting.title).foregroundStyle(.secondary)
            } else if store.mode == .live && number != nil {
                SecureField("Meeting password (if required)", text: $password)
            }
            if attempted, let error = store.errorBanner { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Join") {
                    Task {
                        attempted = true
                        store.errorBanner = nil
                        if let meeting { await store.joinMeeting(meeting, video: true) }
                        else if let number { await store.joinMeeting(number: number, password: password) }
                        else if let url { store.joinLink(url) }
                        if store.activeCall != nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!store.canStartCall || (number == nil && url?.isWebexMeeting != true))
            }
        }
        .disabled(store.startingCall)
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 420)
    }
}
