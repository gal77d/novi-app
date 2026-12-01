import SwiftUI
import PhotosUI
import CoreTransferable
import UniformTypeIdentifiers

/// File-backed transfer avoids loading an entire lecture video into memory.
struct NoviPickedRecording: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("screen-recording-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return NoviPickedRecording(url: copy)
        }
    }
}

