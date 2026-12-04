import Foundation
import CoreGraphics

enum RollMath {
    static func transform(_ notes:[FMNote],ids:Set<Int>,dt:Int,dp:Int,resize:Int) -> [FMNote] {
        let chosen=notes.filter{ids.contains($0.id)}
        guard !chosen.isEmpty else{return notes}
        let start=chosen.map{$0.start+$0.offset}.min() ?? 0
        let end=chosen.map{$0.end+$0.offset+$0.resize}.max() ?? 0
        let pitches=chosen.filter{pitched($0.channel)}.map{Int($0.pitch.rounded())+$0.shift}
        let lower=pitches.min() ?? 0
        let upper=pitches.max() ?? 127
        let time=min(max(dt,-start),max(0,StudioTimeline.maxFrames-end))
        let pitch=min(max(dp,min(0,-lower)),max(0,127-upper))
        let shortest=chosen.map{$0.end-$0.start+$0.resize}.min() ?? 1
        let length=min(max(resize,1-shortest),max(0,StudioTimeline.maxFrames-end-time))
        return notes.map { n in
            guard ids.contains(n.id) else{return n}
            var x=n;x.offset+=time;if pitched(x.channel) {x.shift+=pitch};x.resize+=length;return x
        }
    }
}

    // Screen to musical coordinate and anchored viewport transform.
extension RollMath {
    static func anchoredOffset(point: CGFloat, origin: CGFloat, oldOffset: CGFloat, oldScale: CGFloat, newScale: CGFloat, extent: CGFloat, viewport: CGFloat) -> CGFloat {
        let content = (point-origin+oldOffset)/oldScale
        return clampOffset(content*newScale-(point-origin),extent:extent,viewport:viewport)
    }
    static func clampOffset(_ value:CGFloat,extent:CGFloat,viewport:CGFloat)->CGFloat {
        min(max(0,value),max(0,extent-viewport))
    }
    static func hit(_ point:CGPoint,rects:[(Int,CGRect)])->Int? {
        if let exact=rects.reversed().first(where:{$0.1.contains(point)}) {return exact.0}
        return rects.reversed().filter{$0.1.insetBy(dx:-5,dy:-3).contains(point)}.min{
            hypot($0.1.midX-point.x,$0.1.midY-point.y)<hypot($1.1.midX-point.x,$1.1.midY-point.y)
        }?.0
    }
    static func box(_ a:CGPoint,_ b:CGPoint,rects:[(Int,CGRect)])->Set<Int> {
        let region=CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y))
        return Set(rects.filter{$0.1.intersects(region)}.map{$0.0})
    }
    static func mask(count:Int,muted:Set<Int>,soloed:Set<Int>)->Int32 {
        var result:Int32=0
        for i in 0..<min(max(0,count),31) {
            if muted.contains(i) || (!soloed.isEmpty && !soloed.contains(i)) {result |= Int32(1)<<i}
        }
        return result
    }
}

extension RollMath {
    static func reorder(_ order:[Int],from:Int,to:Int)->[Int] {
        guard from != to,let a=order.firstIndex(of:from),let b=order.firstIndex(of:to) else{return order}
        var copy=order;copy.remove(at:a);copy.insert(from,at:b);return copy
    }
}

extension RollMath {
    static func exclusiveSolo(_ current:Set<Int>,_ channel:Int)->Set<Int> {
        current == [channel] ? [] : [channel]
    }
}

extension RollMath {
    static func pitched(_ channel:Int)->Bool { (0...5).contains(channel) || (8...10).contains(channel) }
    static func pitchRange(_ pitches:[Int])->ClosedRange<Int> {
        let lo=min(127,max(0,(pitches.min() ?? 48)-3))
        let hi=min(127,max(0,(pitches.max() ?? 72)+3))
        let lower=max(0,min(lo,hi-12))
        return lower...min(127,max(hi,lower+12))
    }
    static func semitoneHeight(_ range:ClosedRange<Int>,height:CGFloat)->CGFloat {
        max(0.01,height/CGFloat(range.count))
    }
    static func pitchY(_ pitch:Int,range:ClosedRange<Int>,height:CGFloat)->CGFloat {
        (CGFloat(range.upperBound-pitch)+0.5)*semitoneHeight(range,height:height)
    }
    static func pitchDelta(_ dy:CGFloat,step:CGFloat)->Int {
        Int((-dy/max(0.01,step)).rounded())
    }
}
