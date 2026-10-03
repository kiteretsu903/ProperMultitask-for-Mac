import AppKit

// Keep the trailing capsule unchanged. Tuck only the leading cap under the
// original-size artwork, joining back to full height within the icon width.
enum TaskbarCapsuleContour {
    static func path(in rect:CGRect, reference:CGFloat, leadingInset:CGFloat) -> CGPath {
        let original = TemplateCapsule.path(in:rect,cornerReferenceSize:reference)
        let h = min(rect.width,rect.height)
        let inset = min(max(0,leadingInset),h*0.08)
        guard inset > 0, rect.width > h*1.6 else { return original }
        let start = rect.minX+h/2, end = rect.minX+h
        let ratio = (h-2*inset)/h
        func mapped(_ p:CGPoint) -> CGPoint {
            guard p.x < start else { return p }
            return CGPoint(x:rect.minX+inset+(p.x-rect.minX)*ratio,
                           y:rect.midY+(p.y-rect.midY)*ratio)
        }
        let result=CGMutablePath()
        var previous=CGPoint.zero
        original.applyWithBlock { pointer in
            let e=pointer.pointee
            switch e.type {
            case .moveToPoint:
                previous=e.points[0];result.move(to:mapped(previous))
            case .addLineToPoint:
                let target=e.points[0]
                if abs(previous.y-target.y)<0.001,
                   abs(target.y-rect.minY)<0.001 || abs(target.y-rect.maxY)<0.001,
                   min(previous.x,target.x)<start, max(previous.x,target.x)>end {
                    let y=target.y
                    let innerY=y < rect.midY ? y+inset : y-inset
                    if target.x > previous.x {
                        result.addLine(to:CGPoint(x:start,y:innerY))
                        result.addCurve(to:CGPoint(x:end,y:y),control1:CGPoint(x:start+h/6,y:innerY),control2:CGPoint(x:end-h/6,y:y))
                    } else {
                        result.addLine(to:CGPoint(x:end,y:y))
                        result.addCurve(to:CGPoint(x:start,y:innerY),control1:CGPoint(x:end-h/6,y:y),control2:CGPoint(x:start+h/6,y:innerY))
                    }
                    result.addLine(to:mapped(target))
                } else { result.addLine(to:mapped(target)) }
                previous=target
            case .addQuadCurveToPoint:
                result.addQuadCurve(to:mapped(e.points[1]),control:mapped(e.points[0]));previous=e.points[1]
            case .addCurveToPoint:
                result.addCurve(to:mapped(e.points[2]),control1:mapped(e.points[0]),control2:mapped(e.points[1]));previous=e.points[2]
            case .closeSubpath: result.closeSubpath()
            @unknown default: break
            }
        }
        return result
    }
}
