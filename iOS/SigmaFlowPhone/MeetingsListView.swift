import SwiftUI

/// Screen 1, Your meetings (Paper, 1A: Record is the big button at the foot).
struct MeetingsListView: View {
    let library: PhoneLibrary
    let recorder: PhoneRecorder
    @State private var startFailed = false

    var body: some View {
        VStack(spacing: 0) {
            Text("Meetings")
                .font(DS.Font.pageTitle)
                .foregroundStyle(DS.Color.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DS.Space.headerInset)
                .padding(.top, DS.Space.base)
                .padding(.bottom, DS.Space.wide)

            if !library.meetings.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(library.meetings) { meeting in
                            MeetingRow(meeting: meeting)
                            if meeting.id != library.meetings.last?.id {
                                Rectangle().fill(DS.Color.border).frame(height: 1)
                            }
                        }
                    }
                    .glass(radius: DS.Radius.card)
                }
                .scrollIndicators(.hidden)
            }

            Spacer(minLength: 0)

            RecordButton {
                Task {
                    do {
                        try await recorder.start(into: library.staging)
                    } catch {
                        startFailed = true
                    }
                }
            }
            .padding(.top, DS.Space.roomy)
            .padding(.bottom, DS.Space.wide)
        }
        .padding(.horizontal, DS.Space.pageSide)
        .padding(.top, DS.Space.snug)
        .alert("Microphone is off for SigmaFlow", isPresented: $startFailed) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Turn on the microphone in Settings to record meetings.")
        }
        .onAppear { library.reload() }
        .task { await recordCheck() }
    }
}

private extension MeetingsListView {
    /// `-recordCheck SECONDS` at launch records that long and files it, so the simulator can
    /// test recording without a tap. Debug builds only.
    func recordCheck() async {
        #if DEBUG
        let seconds = UserDefaults.standard.double(forKey: "recordCheck")
        guard seconds > 0, recorder.state == .idle else { return }
        #if targetEnvironment(simulator)
        // The simulator's microphone can't be reached from a shell launch (its audio
        // unit times out), so a tone goes through the same writer instead.
        if let staged = ToneCheck.write(seconds: seconds, into: library.staging) {
            _ = try? library.file(staged: staged, date: .now, seconds: seconds)
        }
        #else
        try? await recorder.start(into: library.staging)
        try? await Task.sleep(for: .seconds(seconds))
        if let staged = recorder.stop() {
            _ = try? library.file(staged: staged.url, date: staged.date, seconds: staged.seconds)
        }
        #endif
        #endif
    }
}

private struct MeetingRow: View {
    let meeting: PhoneMeeting

    var body: some View {
        HStack(spacing: DS.Space.base) {
            VStack(alignment: .leading, spacing: DS.Space.tight) {
                Text(meeting.title ?? meeting.stamp)
                    .font(DS.Font.rowTitleLarge)
                    .foregroundStyle(DS.Color.ink)
                    .lineLimit(1)
                if meeting.title != nil {
                    Text(meeting.stamp)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(meeting.length)
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.inkSecondary)
                .frame(width: DS.Size.lengthColumn, alignment: .trailing)

            // Every meeting waits for the Mac until sending to it is built.
            CarbonIcon(name: "upload")
                .foregroundStyle(DS.Color.dim)
        }
        .padding(.horizontal, DS.Space.rowPadX)
        .padding(.vertical, DS.Space.rowPadY)
    }
}

/// The white ring with the white dot: the recording dot is never red.
private struct RecordButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(DS.Color.record)
                .frame(width: DS.Size.recordDot, height: DS.Size.recordDot)
                .frame(width: DS.Size.recordButton, height: DS.Size.recordButton)
                .background(DS.Color.glass, in: Circle())
                .overlay(Circle().strokeBorder(DS.Color.ink, lineWidth: DS.Size.recordRing))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Record meeting")
    }
}
