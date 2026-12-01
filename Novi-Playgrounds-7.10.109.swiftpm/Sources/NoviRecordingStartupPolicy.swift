import Foundation
import UIKit

/// Diagnostic formatting shared by recording startup and file validation.
enum NoviRecordingStartupPolicy {
    @MainActor
    static func waitForForeground() async throws {
        // Permission dialogs temporarily make the app inactive. Let them dismiss
        // before activating capture; never initiate capture from the background.
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while UIApplication.shared.applicationState != .active {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw NoviRecordingIssue("Return to Novi and tap Record while the notebook is visible.")
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    static func userMessage(_ error: NSError) -> String {
        let details = describe(error)
        let playbackRejected = chain(error).contains { $0.domain == NSOSStatusErrorDomain && $0.code == 561015905 }
        if playbackRejected {
            return "iPadOS rejected the audio session while starting recording. No lecture was added.\n\nDetails: " + details
        }
        return "Recording could not start. No lecture was added.\n\nDetails: " + details
    }

    private static func chain(_ error: NSError) -> [NSError] {
        var result: [NSError] = [], current: NSError? = error
        var seen = Set<ObjectIdentifier>()
        while let item = current, result.count < 6, seen.insert(ObjectIdentifier(item)).inserted {
            result.append(item)
            current = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }

    /// Preserve Apple's underlying error chain; do not collect notebook or transcript content.
    static func describe(_ error: NSError) -> String {
        var parts: [String] = []
        var current: NSError? = error
        var seen = Set<ObjectIdentifier>()
        while let item = current, parts.count < 6 {
            guard seen.insert(ObjectIdentifier(item)).inserted else { break }
            var detail = "\(item.domain) \(item.code): \(item.localizedDescription)"
            if let reason = item.localizedFailureReason { detail += " (\(reason))" }
            parts.append(detail)
            current = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " → ")
    }
}
