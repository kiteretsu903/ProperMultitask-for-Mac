import AppKit

/// Extend only the straight edges of the inner icon, then offset its entire contour.
struct ConcentricCapsule: Hashable {
    let iconSide: CGFloat
    let padding: CGFloat
    var span: CGFloat { iconSide + 2 * padding }
    private static let nominalRadius: CGFloat = ContinuousCapsule.nominalRadius
    // Match the 45-degree corner depth of the concentric offset to ContinuousCapsule.cornerDiagonalDepth.
    private static let shadowPaddingScale: CGFloat = (1 - sqrt(0.5)) / ContinuousCapsule.cornerDiagonalDepth
    var effectiveRadius: CGFloat { iconSide * Self.nominalRadius + padding }
    var cornerExtent: CGFloat { iconSide * ContinuousCapsule.cornerExtent + padding }
    func shadowReference(in size: CGSize) -> CGFloat {
        min(min(size.width,size.height),iconSide+padding*Self.shadowPaddingScale)
    }

    func inset(by amount: CGFloat) -> Self {
        Self(iconSide: iconSide, padding: padding - amount)
    }

    static func launcher(height: CGFloat) -> Self {
        let side = height * 0.65
        return Self(iconSide:side,padding:(height-side)/2)
    }

    // ContinuousCapsule's effective radius is 22% of its side. Keep the
    // same cubic segments as the straight edges grow around the corners.
    func expanded(toRadius radius: CGFloat, progress: CGFloat) -> Self {
        Self(iconSide:iconSide+(radius/Self.nominalRadius-iconSide)*progress,padding:padding*(1-progress))
    }

    // Core Animation interpolates corresponding points. A path union can reorder
    // them as the card grows. Keep the capsule's cubics and offset each by the
    // unit normal arc between its endpoint tangents, computed once at unit scale.
    private struct Point {
        let base: CGPoint
        let offset: CGPoint
    }
    private static let points: [Point] = {
        var result = [Point]()
        var start = CGPoint.zero
        func tangent(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            let dx = b.x-a.x, dy = b.y-a.y, length = hypot(dx,dy)
            return CGPoint(x:dx/length,y:dy/length)
        }
        func normal(_ t: CGPoint, handle: CGFloat = 0) -> CGPoint {
            CGPoint(x:t.y+handle*t.x,y:-t.x+handle*t.y)
        }
        ContinuousCapsule.path(in:CGRect(x:0,y:0,width:1,height:1)).applyWithBlock { pointer in
            let e = pointer.pointee, p = e.points
            switch e.type {
            case .moveToPoint, .addLineToPoint:
                start = p[0]
            case .addCurveToPoint:
                let a = tangent(start,p[0]), b = tangent(p[1],p[2])
                let turn = atan2(a.x*b.y-a.y*b.x,a.x*b.x+a.y*b.y)
                let handle = (4.0/3) * tan(turn/4)
                result.append(Point(base:start,offset:normal(a)))
                result.append(Point(base:p[0],offset:normal(a,handle:handle)))
                result.append(Point(base:p[1],offset:normal(b,handle:-handle)))
                result.append(Point(base:p[2],offset:normal(b)))
                start = p[2]
            default: break
            }
        }
        return result
    }()

    func path(in rect: CGRect) -> CGPath {
        let scale = min(1,min(rect.width,rect.height)/span)
        let side = iconSide*scale, inset = padding*scale
        guard inset > 0 else { return ContinuousCapsule.path(in:rect,cornerReferenceSize:side) }
        let points = Self.points
        func point(_ i: Int) -> CGPoint {
            let p = points[i]
            let x = p.base.x > 0.5 ? rect.maxX-inset-side : rect.minX+inset
            let y = p.base.y > 0.5 ? rect.maxY-inset-side : rect.minY+inset
            return CGPoint(x:x+side*p.base.x+inset*p.offset.x,y:y+side*p.base.y+inset*p.offset.y)
        }
        let path = CGMutablePath()
        path.move(to:point(0))
        for i in stride(from:0,to:points.count,by:4) {
            if i > 0 && points[i].base != points[i-1].base { path.addLine(to:point(i)) }
            path.addCurve(to:point(i+3),control1:point(i+1),control2:point(i+2))
        }
        path.closeSubpath()
        return path
    }
}
