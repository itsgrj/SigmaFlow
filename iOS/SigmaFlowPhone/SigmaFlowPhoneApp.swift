import SwiftUI

@main
struct SigmaFlowPhoneApp: App {
    @State private var library = PhoneLibrary.shared
    @State private var recorder = PhoneRecorder()

    var body: some Scene {
        WindowGroup {
            ZStack {
                Painting()
                MeetingsListView(library: library, recorder: recorder)
            }
            .fullScreenCover(isPresented: .constant(recorder.state != .idle)) {
                ZStack {
                    Painting()
                    RecordingView(library: library, recorder: recorder)
                }
            }
            .preferredColorScheme(.dark)
        }
    }
}
