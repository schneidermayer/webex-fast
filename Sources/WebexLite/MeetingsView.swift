import AppKit
import SwiftUI
import WebexCore

struct MeetingsView: View {
    let store: AppStore
    @State private var showNewMeeting = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Meetings").font(.title2.bold())
                    Text("Join active rooms or start an instant Webex meeting.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await store.createMeeting(title: "Instant Meeting", start: .now, durationMinutes: 30, joinImmediately: true) }
                } label: {
                    Label("Start Instant Meeting", systemImage: "video.badge.plus")
                }
                .buttonStyle(.borderedProminent)

                Button { showNewMeeting = true } label: {
                    Label("Schedule", systemImage: "calendar.badge.plus")
                }
                .buttonStyle(.bordered)
            }
            .padding(16)

            Divider()

            if store.meetings.isEmpty {
                ContentUnavailableView("No upcoming meetings", systemImage: "calendar")
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(store.meetings) { meeting in
                            meetingCard(meeting)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .sheet(isPresented: $showNewMeeting) {
            NewMeetingSheet(store: store)
        }
    }

    private func meetingCard(_ meeting: Meeting) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(meeting.title).font(.headline)
                    if meeting.state == .inProgress {
                        Text("LIVE")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.green, in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
                Text("\(meeting.start.formatted(date: .abbreviated, time: .shortened)) – \(meeting.end.formatted(date: .omitted, time: .shortened)) · Host: \(meeting.hostName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let num = meeting.meetingNumber {
                    Text("Meeting #\(num)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if let link = meeting.webLink ?? meeting.sipAddress.flatMap({ URL(string: "sip:\($0)") }) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link.absoluteString, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy join link")
            }

            Button { Task { await store.joinMeeting(meeting, video: false) } } label: {
                Label("Audio", systemImage: "phone.fill")
            }
            .buttonStyle(.bordered)

            Button { Task { await store.joinMeeting(meeting, video: true) } } label: {
                Label("Join", systemImage: "video.fill")
            }
            .buttonStyle(.borderedProminent)

            Button(role: .destructive) { Task { await store.deleteMeeting(meeting) } } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete meeting")
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct NewMeetingSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var start = Date.now.addingTimeInterval(900)
    @State private var duration = 30
    @State private var joinNow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Schedule Meeting").font(.headline)
            TextField("Meeting title", text: $title).textFieldStyle(.roundedBorder)
            DatePicker("Start", selection: $start)
            Picker("Duration", selection: $duration) {
                Text("15 min").tag(15)
                Text("30 min").tag(30)
                Text("60 min").tag(60)
            }
            .pickerStyle(.segmented)
            Toggle("Join immediately after creating", isOn: $joinNow)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    Task {
                        await store.createMeeting(title: title, start: joinNow ? .now : start, durationMinutes: duration, joinImmediately: joinNow)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

struct JoinMeetingSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    var body: some View {
        let url = URL(string: input.trimmed)
        let meeting = store.meetings.first { $0.meetingNumber?.filter(\.isNumber) == input.filter(\.isNumber) && !input.trimmed.isEmpty }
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
                .disabled(store.activeCall != nil || (meeting == nil && url?.isWebexMeeting != true))
            }
        }
        .padding(24).frame(width: 420)
    }
}
