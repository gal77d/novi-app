import Foundation

enum NoviInkRendererID: String { case noviMetal, legacyPencilKit }

enum NoviInkDebug {
    static var proofMode: Bool {
        get { UserDefaults.standard.bool(forKey: "novi.ink.debug.proof") }
        set { UserDefaults.standard.set(newValue, forKey: "novi.ink.debug.proof") }
    }
    static var captureEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "novi.ink.debug.capture") }
        set { UserDefaults.standard.set(newValue, forKey: "novi.ink.debug.capture") }
    }
}

struct NoviInkDiagnostics {
    var inputSampleCount = 0
    var coalescedSampleCount = 0
    var predictedSampleCount = 0
    var generatedKnotCount = 0
    var generatedVertexCount = 0
    var renderedFrameCount = 0
    var rendererID: NoviInkRendererID = .noviMetal
}
