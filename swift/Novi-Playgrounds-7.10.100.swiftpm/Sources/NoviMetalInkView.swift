import UIKit
import MetalKit
import os.signpost
import Darwin

private struct NoviMetalUniforms {
    var viewport: SIMD2<Float>
    var zoom: Float
    var offset: SIMD2<Float>
    var color: SIMD4<Float>
}

/// Dedicated renderer for Novi's ordinary Pen.
///
/// There is exactly one live mesh. Predicted Pencil positions are folded into that
/// mesh rather than rendered as a second overlay, eliminating the parallel/duplicate
/// line failure mode. Settled strokes are packed into GPU batches and the live upload
/// rotates through three shared buffers to avoid rewriting a buffer still in flight.
final class NoviMetalInkView: MTKView, MTKViewDelegate {
    private final class CachedStrokeBatch {
        var buffer: MTLBuffer
        var vertexCount: Int
        var capacityBytes: Int
        let color: SIMD4<Float>

        init(buffer: MTLBuffer, vertexCount: Int, capacityBytes: Int, color: SIMD4<Float>) {
            self.buffer = buffer
            self.vertexCount = vertexCount
            self.capacityBytes = capacityBytes
            self.color = color
        }
    }

    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let signposter = OSSignposter(subsystem: "com.novi.ink", category: "Metal")

    private var settledBatches: [CachedStrokeBatch] = []
    private let maxSettledBatchVertices = 72_000

    private var liveBuffers: [MTLBuffer?] = [nil, nil, nil]
    private var liveCapacities: [Int] = [0, 0, 0]
    private var liveSlot = 0
    private var activeBuffer: MTLBuffer?
    private var activeVertexCount = 0
    private var activeColor = NoviPenConfiguration.everyday.colorRGBA

    private var cameraZoom: Float = 1
    private var cameraOffset = SIMD2<Float>(repeating: 0)
    private(set) var renderedFrameCount = 0

    init() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            fatalError("Metal is required for NoviInkEngine")
        }
        commandQueue = queue

        let library = try! device.makeLibrary(source: NoviInkMetalSource.source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "noviInkVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "noviInkFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.sampleCount = 1
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try! device.makeRenderPipelineState(descriptor: descriptor)

        super.init(frame: .zero, device: device)
        delegate = self
        framebufferOnly = true
        colorPixelFormat = .bgra8Unorm
        isPaused = true
        enableSetNeedsDisplay = false
        presentsWithTransaction = false
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        isOpaque = false
        backgroundColor = .clear
        layer.isOpaque = false
        isUserInteractionEnabled = false
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let screen = window?.windowScene?.screen {
            preferredFramesPerSecond = max(60, screen.maximumFramesPerSecond)
        }
        requestRender()
    }

    func setDocument(_ document: NoviInkDocument) {
        settledBatches.removeAll(keepingCapacity: true)
        for stroke in document.strokes {
            appendToSettledBatches(stroke)
        }
        requestRender()
    }

    func setActive(mesh: NoviStrokeMesh?, configuration: NoviPenConfiguration) {
        activeColor = configuration.colorRGBA
        activeVertexCount = uploadLive(mesh)
        requestRender()
    }

    /// Atomically swaps the live mesh for the finalized settled stroke.
    func finishActiveStroke(_ stroke: NoviStroke) {
        activeVertexCount = 0
        activeBuffer = nil
        appendToSettledBatches(stroke)
        requestRender()
    }

    func clearActive() {
        guard activeVertexCount != 0 || activeBuffer != nil else { return }
        activeVertexCount = 0
        activeBuffer = nil
        requestRender()
    }

    func setCamera(zoom: CGFloat, offset: CGPoint) {
        let nextZoom = Float(max(0.0001, zoom))
        let nextOffset = SIMD2(Float(offset.x), Float(offset.y))
        let delta = nextOffset - cameraOffset
        let moved = delta.x * delta.x + delta.y * delta.y > 0.0001
        guard moved || abs(nextZoom - cameraZoom) > 0.000_01 else { return }
        cameraZoom = nextZoom
        cameraOffset = nextOffset
        requestRender()
    }

    func requestRender() {
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        draw()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // The next explicit camera/input frame uses the new drawable size.
    }

    func draw(in view: MTKView) {
        guard let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable,
              let command = commandQueue.makeCommandBuffer() else { return }

        if let attachment = pass.colorAttachments[0] {
            attachment.loadAction = .clear
            attachment.clearColor = MTLClearColorMake(0, 0, 0, 0)
        }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }

        let interval = signposter.beginInterval("ink-frame")
        encoder.setRenderPipelineState(pipeline)

        for batch in settledBatches {
            draw(buffer: batch.buffer, vertexCount: batch.vertexCount, color: batch.color, encoder: encoder)
        }
        if let activeBuffer, activeVertexCount > 0 {
            draw(buffer: activeBuffer, vertexCount: activeVertexCount, color: activeColor, encoder: encoder)
        }

        encoder.endEncoding()
        command.present(drawable)
        command.commit()
        renderedFrameCount &+= 1
        signposter.endInterval("ink-frame", interval)
    }

    private func draw(
        buffer: MTLBuffer,
        vertexCount: Int,
        color: SIMD4<Float>,
        encoder: MTLRenderCommandEncoder
    ) {
        guard vertexCount > 0 else { return }
        var uniforms = NoviMetalUniforms(
            viewport: SIMD2(Float(max(1, bounds.width)), Float(max(1, bounds.height))),
            zoom: cameraZoom,
            offset: cameraOffset,
            color: color
        )
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<NoviMetalUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<NoviMetalUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
    }

    private func uploadLive(_ mesh: NoviStrokeMesh?) -> Int {
        guard let mesh, !mesh.vertices.isEmpty, let device else {
            activeBuffer = nil
            return 0
        }

        liveSlot = (liveSlot + 1) % liveBuffers.count
        let byteCount = mesh.vertices.count * MemoryLayout<NoviInkVertexRecord>.stride
        if liveBuffers[liveSlot] == nil || liveCapacities[liveSlot] < byteCount {
            var capacity = max(4_096, liveCapacities[liveSlot])
            while capacity < byteCount { capacity *= 2 }
            liveBuffers[liveSlot] = device.makeBuffer(length: capacity, options: .storageModeShared)
            liveCapacities[liveSlot] = capacity
        }
        guard let buffer = liveBuffers[liveSlot] else {
            activeBuffer = nil
            return 0
        }

        mesh.vertices.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress {
                memcpy(buffer.contents(), base, bytes.count)
            }
        }
        activeBuffer = buffer
        return mesh.vertices.count
    }

    private func appendToSettledBatches(_ stroke: NoviStroke) {
        guard let mesh = stroke.finalMesh, !mesh.vertices.isEmpty else { return }
        let color = stroke.configuration.colorRGBA
        if let last = settledBatches.last,
           sameColor(last.color, color),
           last.vertexCount + mesh.vertices.count <= maxSettledBatchVertices {
            append(mesh.vertices, to: last)
            return
        }
        if let batch = makeBatch(vertices: mesh.vertices, color: color) {
            settledBatches.append(batch)
        }
    }

    private func sameColor(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
        abs(a.x - b.x) < 0.000_01 &&
        abs(a.y - b.y) < 0.000_01 &&
        abs(a.z - b.z) < 0.000_01 &&
        abs(a.w - b.w) < 0.000_01
    }

    private func makeBatch(
        vertices: [NoviInkVertexRecord],
        color: SIMD4<Float>
    ) -> CachedStrokeBatch? {
        guard !vertices.isEmpty, let device else { return nil }
        let byteCount = vertices.count * MemoryLayout<NoviInkVertexRecord>.stride
        var capacity = 4_096
        while capacity < byteCount { capacity *= 2 }
        guard let buffer = device.makeBuffer(length: capacity, options: .storageModeShared) else { return nil }
        vertices.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { memcpy(buffer.contents(), base, bytes.count) }
        }
        return CachedStrokeBatch(
            buffer: buffer,
            vertexCount: vertices.count,
            capacityBytes: capacity,
            color: color
        )
    }

    private func append(_ vertices: [NoviInkVertexRecord], to batch: CachedStrokeBatch) {
        guard !vertices.isEmpty, let device else { return }
        let stride = MemoryLayout<NoviInkVertexRecord>.stride
        let oldBytes = batch.vertexCount * stride
        let newBytes = vertices.count * stride
        let required = oldBytes + newBytes

        if required > batch.capacityBytes {
            var capacity = max(4_096, batch.capacityBytes)
            while capacity < required { capacity *= 2 }
            guard let replacement = device.makeBuffer(length: capacity, options: .storageModeShared) else { return }
            if oldBytes > 0 { memcpy(replacement.contents(), batch.buffer.contents(), oldBytes) }
            vertices.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress {
                    memcpy(replacement.contents().advanced(by: oldBytes), base, bytes.count)
                }
            }
            batch.buffer = replacement
            batch.capacityBytes = capacity
        } else {
            vertices.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress {
                    memcpy(batch.buffer.contents().advanced(by: oldBytes), base, bytes.count)
                }
            }
        }
        batch.vertexCount += vertices.count
    }
}

private enum NoviInkMetalSource {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Vertex {
        float2 position;
        float edge;
        float opacity;
    };

    struct Uniforms {
        float2 viewport;
        float zoom;
        float2 offset;
        float4 color;
    };

    struct Raster {
        float4 position [[position]];
        float opacity;
        float edge;
    };

    vertex Raster noviInkVertex(
        const device Vertex *vertices [[buffer(0)]],
        constant Uniforms &u [[buffer(1)]],
        uint id [[vertex_id]]
    ) {
        const float2 p = vertices[id].position * u.zoom - u.offset;
        Raster out;
        out.position = float4(
            (p.x / u.viewport.x) * 2.0 - 1.0,
            1.0 - (p.y / u.viewport.y) * 2.0,
            0.0,
            1.0
        );
        out.opacity = vertices[id].opacity;
        out.edge = vertices[id].edge;
        return out;
    }

    fragment float4 noviInkFragment(
        Raster in [[stage_in]],
        constant Uniforms &u [[buffer(0)]]
    ) {
        // Analytic antialiasing avoids the extra MSAA resolve pass. fwidth adapts
        // the feather to the actual on-screen footprint, including zoomed 0.3 pt ink.
        const float distanceToEdge = abs(in.edge);
        const float aa = max(fwidth(distanceToEdge) * 1.15, 0.0125);
        const float coverage = 1.0 - smoothstep(1.0 - aa, 1.0, distanceToEdge);
        const float alpha = u.color.a * in.opacity * coverage;
        return float4(u.color.rgb, alpha);
    }
    """
}
