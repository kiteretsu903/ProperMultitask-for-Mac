import AppKit
import CGSPrivate

/// The existing passage sampled into CA mesh keyframes. Source/window coordinates
/// stay Cocoa-global at the API boundary; the passage itself uses top-left pixels.
struct GenieLayerTrajectory {
    let source: CGRect
    let viewport: CGRect
    let target: CGRect
    let direction: GenieDirection
    let corrected: CGRect?
    let pixel: CGFloat
    let easing: EasingType
    var timing: GenieTimingProfile = .standard
    var columns: Int { vertical ? 2 : 20 }
    var rows: Int { vertical ? 20 : 2 }
    private var vertical: Bool { direction == .bottom || direction == .top || direction == .auto }
    func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x:(point.x-viewport.minX)/viewport.width,y:(point.y+viewport.maxY)/viewport.height)
    }
    var from: [CGPoint] {
        (0..<columns*rows).map { i in
            local(CGPoint(x:source.minX+CGFloat(i%columns)/CGFloat(columns-1)*source.width,
                          y:-source.maxY+CGFloat(i/columns)/CGFloat(rows-1)*source.height))
        }
    }
    func points(at progress: Double) -> [CGPoint] {
        let progress = timing.value(progress)
        let retreat = CGFloat(easing.function(progress))
        var frame=source
        if let corrected {
            frame.origin.x += (corrected.minX-source.minX)*retreat
            frame.origin.y += (corrected.minY-source.minY)*retreat
        }
        let passage=GeniePassage(frame:CGRect(x:frame.minX,y:-frame.maxY,width:frame.width,height:frame.height),
            entry:CGRect(x:target.minX,y:-target.maxY,width:target.width,height:target.height),
            direction:direction,time:CGFloat(progress),pixel:pixel)
        return (0..<columns*rows).map { i in
            let x=CGFloat(i%columns)/CGFloat(columns-1),y=CGFloat(i/columns)/CGFloat(rows-1)
            return local(passage.hasVisibleArea ? passage.point(x:x,y:y) : passage.terminalPoint(x:x,y:y))
        }
    }
    /// Maps the live backdrop's outline through exactly the same prepared mesh.
    /// Native behind-window blur cannot itself be rasterized/mesh transformed.
    func materialOutline(at progress:Double,inset:CGFloat,radius:CGFloat) -> CGPath {
        let mesh=points(at:progress)
        func map(_ p:CGPoint)->CGPoint {
            let x=min(1,max(0,p.x/source.width))*CGFloat(columns-1)
            let y=min(1,max(0,p.y/source.height))*CGFloat(rows-1)
            let col=min(columns-2,Int(x)),row=min(rows-2,Int(y))
            let tx=x-CGFloat(col),ty=y-CGFloat(row)
            let a=mesh[row*columns+col],b=mesh[row*columns+col+1]
            let c=mesh[(row+1)*columns+col],d=mesh[(row+1)*columns+col+1]
            let px=(a.x+(b.x-a.x)*tx)*(1-ty)+(c.x+(d.x-c.x)*tx)*ty
            let py=(a.y+(b.y-a.y)*tx)*(1-ty)+(c.y+(d.y-c.y)*tx)*ty
            return CGPoint(x:px*viewport.width,y:py*viewport.height)
        }
        let rect=CGRect(origin:.zero,size:source.size).insetBy(dx:inset,dy:inset)
        let outline=CGPath(roundedRect:rect,cornerWidth:radius,cornerHeight:radius,transform:nil)
        let path=CGMutablePath();var last=CGPoint.zero;var first=CGPoint.zero
        outline.applyWithBlock { element in
            let e=element.pointee
            switch e.type {
            case .moveToPoint:last=e.points[0];first=last;path.move(to:map(last))
            case .addLineToPoint:
                let end=e.points[0]
                for i in 1...24 {let t=CGFloat(i)/24;path.addLine(to:map(CGPoint(x:last.x+(end.x-last.x)*t,y:last.y+(end.y-last.y)*t)))}
                last=end
            case .addCurveToPoint:
                let a=last,b=e.points[0],c=e.points[1],d=e.points[2]
                for i in 1...8 {let t=CGFloat(i)/8,u=1-t;path.addLine(to:map(CGPoint(x:u*u*u*a.x+3*u*u*t*b.x+3*u*t*t*c.x+t*t*t*d.x,y:u*u*u*a.y+3*u*u*t*b.y+3*u*t*t*c.y+t*t*t*d.y)))}
                last=d
            case .closeSubpath:path.addLine(to:map(first));path.closeSubpath()
            default:break
            }
        }
        return path
    }
    func nativeMaterialOutline(_ outline: CGPath, at progress: Double) -> CGPath {
        if progress == 0 {
            var offset = CGAffineTransform(translationX:source.minX-viewport.minX,y:viewport.maxY-source.maxY)
            return outline.copy(using:&offset)!
        }
        let mesh=points(at:progress)
        func map(_ p:CGPoint)->CGPoint {
            let x=min(1,max(0,p.x/source.width))*CGFloat(columns-1)
            let y=min(1,max(0,p.y/source.height))*CGFloat(rows-1)
            let col=min(columns-2,Int(x)),row=min(rows-2,Int(y))
            let tx=x-CGFloat(col),ty=y-CGFloat(row)
            let a=mesh[row*columns+col],b=mesh[row*columns+col+1]
            let c=mesh[(row+1)*columns+col],d=mesh[(row+1)*columns+col+1]
            let px=(a.x+(b.x-a.x)*tx)*(1-ty)+(c.x+(d.x-c.x)*tx)*ty
            let py=(a.y+(b.y-a.y)*tx)*(1-ty)+(c.y+(d.y-c.y)*tx)*ty
            return CGPoint(x:px*viewport.width,y:py*viewport.height)
        }
        var sampled: [CGPoint] = [], last = CGPoint.zero, first = CGPoint.zero
        outline.applyWithBlock { e in
            let e=e.pointee, p=e.points
            switch e.type {
            case .moveToPoint: first=p[0];last=p[0]; sampled.append(map(last))
            case .addLineToPoint:
                let start=last,end=p[0]
                for i in 1...64 {
                    let t=CGFloat(i)/64
                    sampled.append(map(CGPoint(x:start.x+(end.x-start.x)*t,y:start.y+(end.y-start.y)*t)))
                }
                last=end
            case .addCurveToPoint:
                let a=last,b=p[0],c=p[1],d=p[2]
                for i in 1...16 {
                    let t=CGFloat(i)/16,u=1-t
                    sampled.append(map(CGPoint(x:u*u*u*a.x+3*u*u*t*b.x+3*u*t*t*c.x+t*t*t*d.x,
                                               y:u*u*u*a.y+3*u*u*t*b.y+3*u*t*t*c.y+t*t*t*d.y)))
                }
                last=d
            case .closeSubpath:
                // CGPath starts this rounded rectangle midway along a side.
                // The closing line needs the same nonlinear sampling as every
                // other edge; closing the deformed path directly cuts it off.
                let start=last,end=first
                for i in 1...64 {
                    let t=CGFloat(i)/64
                    sampled.append(map(CGPoint(x:start.x+(end.x-start.x)*t,y:start.y+(end.y-start.y)*t)))
                }
                last=end
            default: preconditionFailure("Unexpected rounded-rectangle element")
            }
        }
        // Collapsed source rows occupy a subpixel seam. Remove coincident points
        // before fitting tangent-continuous cubic segments through the samples.
        var points: [CGPoint] = []
        func distance(_ a: CGPoint,_ b: CGPoint) -> CGFloat { hypot(a.x-b.x,a.y-b.y) }
        for p in sampled where points.last.map({ distance($0,p) > pixel/2 }) ?? true { points.append(p) }
        if points.count > 2, distance(points[0],points.last!) < pixel/2 { points.removeLast() }
        guard points.count >= 3 else {
            let collapsed = CGMutablePath()
            if let first = sampled.first { collapsed.move(to:first) }
            for point in sampled.dropFirst() { collapsed.addLine(to:point) }
            collapsed.closeSubpath(); return collapsed
        }
        func tangent(_ i: Int) -> CGPoint {
            let p=points[i],a=points[(i+points.count-1)%points.count],b=points[(i+1)%points.count]
            let da=distance(a,p),db=distance(p,b)
            let x=(p.x-a.x)/da+(b.x-p.x)/db,y=(p.y-a.y)/da+(b.y-p.y)/db
            let length=hypot(x,y)
            if length < 0.000001 { return .zero }
            let amount=min(da,db)/length
            return CGPoint(x:x*amount,y:y*amount)
        }
        let path=CGMutablePath();path.move(to:points[0])
        for i in points.indices {
            let j=(i+1)%points.count,a=points[i],b=points[j],ta=tangent(i),tb=tangent(j)
            path.addCurve(to:b,control1:CGPoint(x:a.x+ta.x/3,y:a.y+ta.y/3),
                          control2:CGPoint(x:b.x-tb.x/3,y:b.y-tb.y/3))
        }
        path.closeSubpath()
        return path
    }
    func mesh(at progress: Double) -> AnyObject? {
        let a=from,b=points(at:progress)
        return a.withUnsafeBufferPointer { ap in b.withUnsafeBufferPointer { bp in
            GWMCreateLayerMesh(ap.baseAddress!,bp.baseAddress!,UInt(columns),UInt(rows)) as AnyObject?
        } }
    }
}
