import SwiftUI

/// Screen 2, recording (Paper, 2A: the words as they're said). The lines card fills from
/// the live transcriber, which comes with transcription on the phone; until then it is
/// the empty glass.
struct RecordingView: View {
    let library: PhoneLibrary
    let recorder: PhoneRecorder

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.base) {
                Circle()
                    .fill(DS.Color.record)
                    .frame(width: DS.Size.recDot, height: DS.Size.recDot)
                    .opacity(recorder.state == .paused ? 0 : 1)
                Text(recorder.state == .paused ? "PAUSED" : "REC")
                    .font(DS.Font.eyebrow)
                    .tracking(DS.Font.eyebrowTracking)
                    .foregroundStyle(DS.Color.ink)
                SteadyNumber(text: MeetingNaming.clock(recorder.seconds), font: DS.Font.pageTitle)
                    .foregroundStyle(DS.Color.ink)
                Meter(level: recorder.level)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.headerInset)
            .padding(.top, DS.Space.base)
            .padding(.bottom, DS.Space.roomy)

            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glass(radius: DS.Radius.card)

            HStack(spacing: DS.Space.controlsGap) {
                Button { recorder.togglePause() } label: {
                    CarbonIcon(name: recorder.state == .paused ? "play--filled--alt" : "pause--filled",
                               size: DS.Size.controlIcon)
                        .foregroundStyle(DS.Color.ink)
                        .frame(width: DS.Size.pauseButton, height: DS.Size.pauseButton)
                        .glass(radius: DS.Size.pauseButton / 2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(recorder.state == .paused ? "Resume" : "Pause")

                Button(action: stop) {
                    RoundedRectangle(cornerRadius: DS.Radius.control)
                        .fill(DS.Color.ink)
                        .frame(width: DS.Size.stopSquare, height: DS.Size.stopSquare)
                        .frame(width: DS.Size.recordButton, height: DS.Size.recordButton)
                        .background(DS.Color.glass, in: Circle())
                        .overlay(Circle().strokeBorder(DS.Color.ink, lineWidth: DS.Size.recordRing))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop")

                // Keeps Stop in the middle.
                Color.clear.frame(width: DS.Size.pauseButton, height: DS.Size.pauseButton)
            }
            .padding(.vertical, DS.Space.wide)
        }
        .padding(.horizontal, DS.Space.pageSide)
        .padding(.top, DS.Space.snug)
    }

    private func stop() {
        guard let staged = recorder.stop() else { return }
        _ = try? library.file(staged: staged.url, date: staged.date, seconds: staged.seconds)
    }
}

/// The green dots: lit from the left with the level.
private struct Meter: View {
    let level: Double

    var body: some View {
        let lit = Int((level * Double(DS.Size.meterDots)).rounded())
        HStack(spacing: DS.Size.meterGap) {
            ForEach(0..<DS.Size.meterDots, id: \.self) { index in
                Circle()
                    .fill(index < lit ? DS.Color.meterGreen : DS.Color.meterOff)
                    .frame(width: DS.Size.meterDot, height: DS.Size.meterDot)
            }
        }
    }
}
