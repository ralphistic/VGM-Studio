import Foundation

enum RollMath {
    static func transform(_ notes:[FMNote],ids:Set<Int>,dt:Int,dp:Int,resize:Int) -> [FMNote] {
        let chosen=notes.filter{ids.contains($0.id)}
        guard !chosen.isEmpty else{return notes}
        let start=chosen.map{$0.start+$0.offset}.min() ?? 0
        let end=chosen.map{$0.end+$0.offset+$0.resize}.max() ?? 0
        let lower=chosen.map{Int($0.pitch.rounded())+$0.shift}.min() ?? 0
        let upper=chosen.map{Int($0.pitch.rounded())+$0.shift}.max() ?? 127
        let time=min(max(dt,-start),max(0,2646000-end))
        let pitch=min(max(dp,-lower),127-upper)
        let shortest=chosen.map{$0.end-$0.start+$0.resize}.min() ?? 1
        let length=min(max(resize,1-shortest),max(0,2646000-end-time))
        return notes.map { n in
            guard ids.contains(n.id) else{return n}
            var x=n;x.offset+=time;x.shift+=pitch;x.resize+=length;return x
        }
    }
}
