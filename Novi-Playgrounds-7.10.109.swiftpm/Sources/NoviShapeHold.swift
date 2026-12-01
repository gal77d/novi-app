import UIKit
import PencilKit

/// Geometry is derived from PencilKit's committed path, preserving zoom, ink and transforms.
enum NoviHeldShape {
    case line, ellipse, rectangle, triangle

    static func recognize(_ points: [CGPoint]) -> NoviHeldShape? {
        guard points.count >= 3, let first = points.first, let last = points.last else { return nil }
        let box = bounds(points)
        let extent = max(box.width, box.height)
        guard extent >= 30 else { return nil }
        let length = zip(points, points.dropFirst()).reduce(CGFloat.zero) { $0 + distance($1.0, $1.1) }
        let direct = distance(first, last)
        if direct / max(length, 1) > 0.84 {
            let deviation = points.map { segmentDistance($0, first, last) }.max() ?? 0
            if deviation < max(7, extent * 0.08) { return .line }
        }
        guard direct < extent * 0.22, min(box.width, box.height) > 20,
              length > extent * 2, length < extent * 5 else { return nil }
        let normalized = points.map { CGPoint(x: ($0.x-box.midX)/(box.width/2), y: ($0.y-box.midY)/(box.height/2)) }
        let ellipseError = normalized.reduce(CGFloat.zero) { $0 + abs(hypot($1.x, $1.y)-1) } / CGFloat(points.count)
        if ellipseError < 0.16 { return .ellipse }
        let corners = [CGPoint(x: box.minX,y: box.minY),CGPoint(x: box.maxX,y: box.minY),CGPoint(x: box.maxX,y: box.maxY),CGPoint(x: box.minX,y: box.maxY)]
        if edgeError(points, corners) < extent * 0.065,
           corners.allSatisfy({ corner in points.contains { distance($0, corner) < extent * 0.22 } }) { return .rectangle }
        let triangle = [CGPoint(x: box.midX,y: box.minY),CGPoint(x: box.maxX,y: box.maxY),CGPoint(x: box.minX,y: box.maxY)]
        if edgeError(points, triangle) < extent * 0.08 { return .triangle }
        return nil
    }
    func path(_ source: [CGPoint]) -> [CGPoint] {
        guard let first = source.first, let last = source.last else { return [] }
        var box = Self.bounds(source)
        switch self {
        case .line: return [first, CGPoint(x:(first.x+last.x)/2,y:(first.y+last.y)/2), last]
        case .ellipse:
            if min(box.width,box.height)/max(box.width,box.height) > 0.85 {
                let side = (box.width+box.height)/2
                box = CGRect(x:box.midX-side/2,y:box.midY-side/2,width:side,height:side)
            }
            return (0...96).map { i in
                let a = CGFloat(i) * .pi * 2 / 96
                return CGPoint(x:box.midX+cos(a)*box.width/2,y:box.midY+sin(a)*box.height/2)
            }
        case .rectangle:
            return polygon([CGPoint(x:box.minX,y:box.minY),CGPoint(x:box.maxX,y:box.minY),CGPoint(x:box.maxX,y:box.maxY),CGPoint(x:box.minX,y:box.maxY)])
        case .triangle:
            return polygon([CGPoint(x:box.midX,y:box.minY),CGPoint(x:box.maxX,y:box.maxY),CGPoint(x:box.minX,y:box.maxY)])
        }
    }
    private func polygon(_ corners:[CGPoint]) -> [CGPoint] {
        var result:[CGPoint] = []
        for i in corners.indices {
            let a=corners[i], b=corners[(i+1)%corners.count]
            for j in 0..<16 { let t=CGFloat(j)/16; result.append(CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t)) }
        }
        return result + [corners[0]]
    }
    static func bounds(_ points:[CGPoint]) -> CGRect {
        let xs=points.map(\.x), ys=points.map(\.y)
        return CGRect(x:xs.min() ?? 0,y:ys.min() ?? 0,width:(xs.max() ?? 0)-(xs.min() ?? 0),height:(ys.max() ?? 0)-(ys.min() ?? 0))
    }
    static func distance(_ a:CGPoint,_ b:CGPoint)->CGFloat { hypot(a.x-b.x,a.y-b.y) }
    static func segmentDistance(_ p:CGPoint,_ a:CGPoint,_ b:CGPoint)->CGFloat {
        let dx=b.x-a.x,dy=b.y-a.y
        let t=max(0,min(1,((p.x-a.x)*dx+(p.y-a.y)*dy)/max(dx*dx+dy*dy,0.001)))
        return distance(p,CGPoint(x:a.x+t*dx,y:a.y+t*dy))
    }
    static func edgeError(_ points:[CGPoint],_ corners:[CGPoint])->CGFloat {
        points.reduce(CGFloat.zero) { sum,p in sum + (corners.indices.map { segmentDistance(p,corners[$0],corners[($0+1)%corners.count]) }.min() ?? 0) } / CGFloat(points.count)
    }
}

/// Passive recognizer never transitions to recognized: PencilKit keeps ownership.
final class NoviShapeHoldGesture: UIGestureRecognizer {
    var began: (() -> Void)?
    var committed: ((NoviHeldShape) -> Void)?
    var preview: (([CGPoint]?) -> Void)?
    private var feedback: UICanvasFeedbackGenerator?
    private var points:[CGPoint] = []
    private var work:DispatchWorkItem?
    private(set) var shape:NoviHeldShape?
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches:Set<UITouch>, with event:UIEvent) {
        guard let touch=touches.first, touch.type == .pencil, let view else { state = .failed; return }
        feedback = UICanvasFeedbackGenerator(view: view)
        feedback?.prepare()
        points=[touch.location(in:view)];shape=nil;began?()
    }
    override func touchesMoved(_ touches:Set<UITouch>, with event:UIEvent) {
        guard let touch=touches.first,let view else{return}
        let p=touch.location(in:view)
        guard points.last.map({NoviHeldShape.distance($0,p)>2}) ?? true else{return}
        points.append(p);work?.cancel();shape=nil;preview?(nil)
        let task=DispatchWorkItem { [weak self] in
            guard let self else{return}
            self.shape=NoviHeldShape.recognize(self.points)
            if let shape = self.shape { self.preview?(shape.path(self.points)); self.feedback?.alignmentOccurred(at: self.points.last ?? .zero) }
        }
        work=task;DispatchQueue.main.asyncAfter(deadline:.now()+1.0,execute:task)
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        work?.cancel()
        if let shape { committed?(shape) }
        state = .failed
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) { work?.cancel();state = .cancelled }
    override func reset() { work?.cancel();points=[];shape=nil;preview?(nil);super.reset() }
}

final class NoviShapeHoldController: NSObject, UIGestureRecognizerDelegate {
    private weak var canvas:PKCanvasView?
    private let gesture=NoviShapeHoldGesture(target:nil,action:nil)
    private var before=PKDrawing()
    private let previewLayer = CAShapeLayer()
    private var generation=0
    private var pendingCommit=false
    var isHoldingShape: Bool { pendingCommit || gesture.shape != nil }
    private var strokeStarted=Date()
    init(canvas:PKCanvasView) {
        self.canvas=canvas
        super.init()
        gesture.cancelsTouchesInView=false
        gesture.delaysTouchesBegan=false
        gesture.delaysTouchesEnded=false
        gesture.allowedTouchTypes=[NSNumber(value:UITouch.TouchType.pencil.rawValue)]
        gesture.delegate=self
        gesture.began={ [weak self] in
            guard let self,let canvas=self.canvas else{return}
            self.pendingCommit=false;self.generation += 1;self.before=canvas.drawing;self.strokeStarted=Date()
        }
        gesture.committed={ [weak self] shape in
            guard let self else{return}
            self.pendingCommit=true
            self.commit(shape,generation:self.generation,attempt:0)
        }
        previewLayer.fillColor = nil
        previewLayer.lineCap = .round
        previewLayer.lineJoin = .round
        canvas.layer.addSublayer(previewLayer)
        gesture.preview = { [weak self] points in
            guard let self, let canvas = self.canvas else { return }
            guard let points, let first = points.first else { self.previewLayer.path = nil; return }
            let path = UIBezierPath(); path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
            if let tool = canvas.tool as? PKInkingTool {
                self.previewLayer.strokeColor = tool.color.cgColor
                self.previewLayer.lineWidth = max(1, tool.width * canvas.zoomScale)
            }
            self.previewLayer.path = path.cgPath
        }
        canvas.addGestureRecognizer(gesture)
    }
    func setEnabled(_ enabled:Bool) { if gesture.isEnabled != enabled { generation += 1;pendingCommit=false;gesture.isEnabled=enabled } }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith otherGestureRecognizer:UIGestureRecognizer)->Bool { true }
    private func commit(_ shape:NoviHeldShape,generation:Int,attempt:Int) {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.06) { [weak self] in
            guard let self,let canvas=self.canvas,self.generation==generation,self.gesture.isEnabled else{return}
            guard canvas.drawing.strokes.count==self.before.strokes.count+1,
                  let last=canvas.drawing.strokes.last,
                  last.path.creationDate >= self.strokeStarted.addingTimeInterval(-0.5) else {
                if attempt<5 { self.commit(shape,generation:generation,attempt:attempt+1) } else { self.pendingCommit=false };return
            }
            self.pendingCommit=false
            let samples=Array(last.path.interpolatedPoints(by:.distance(2)))
            guard let sample=samples.first else{return}
            let locations=shape.path(samples.map(\.location))
            guard locations.count>=3 else{return}
            let points=locations.enumerated().map { i,p in
                PKStrokePoint(location:p,timeOffset:Double(i)*0.01,size:sample.size,opacity:sample.opacity,force:sample.force,azimuth:sample.azimuth,altitude:sample.altitude)
            }
            let stroke=PKStroke(ink:last.ink,path:PKStrokePath(controlPoints:points,creationDate:last.path.creationDate),transform:last.transform,mask:last.mask)
            // Undo the entire held gesture; redo restores the exact snapped path.
            let previous=self.before
            canvas.undoManager?.registerUndo(withTarget:self) { $0.restore(previous) }
            canvas.drawing=PKDrawing(strokes:Array(canvas.drawing.strokes.dropLast())+[stroke])
            canvas.delegate?.canvasViewDrawingDidChange?(canvas)
        }
    }
    private func restore(_ drawing:PKDrawing) {
        guard let canvas else{return}
        let previous=canvas.drawing
        canvas.undoManager?.registerUndo(withTarget:self) { $0.restore(previous) }
        canvas.drawing=drawing
        canvas.delegate?.canvasViewDrawingDidChange?(canvas)
    }
}
