import Foundation

/// A notebook keeps its original microphone recorder across view recreation.
/// The existing engine enforces one active microphone owner for the application.
@MainActor
enum NoviLectureSessionRegistry {
    private static var sessions: [UUID: LectureRecorder] = [:]
    static func recorder(for notebookID: UUID) -> LectureRecorder {
        if let existing = sessions[notebookID] { return existing }
        let recorder = LectureRecorder()
        sessions[notebookID] = recorder
        return recorder
    }
}
