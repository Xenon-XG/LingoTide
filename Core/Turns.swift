import Foundation

/// Local labels in a powerset model are reset inside each window. They never
/// become meeting speaker numbers; only the embedding bank can supply those.
struct TurnMap {
    var cuts: [Int] = []
    var overlap = false
    var uncertain = false
    private struct Run {
        let tag: Int32
        var first: Int
        var last: Int
        var length: Int { last-first }
    }
    init(classes: [Int32], samples: [Float]) {
        guard classes.count > 15 else { return }
        var runs = [Run]()
        for (i,k) in classes.enumerated() {
            if runs.last?.tag == k { runs[runs.count-1].last += 1 }
            else { runs.append(Run(tag: k,first: i,last: i+1)) }
        }
        // A persistent pair of active speakers. Mid-window IDs can permute,
        // so this is only a review signal, not a separation algorithm.
        var together = 0
        for k in classes {
            together = k >= 4 ? together+1 : 0
            if together >= 10 { overlap = true }
        }
        guard !overlap else { return }
        var voices = [Run]()
        for run in runs where (1...3).contains(run.tag) && run.length >= 9 {
            if let last = voices.last, last.tag == run.tag && run.first-last.last < 17 {
                voices[voices.count-1].last = run.last
            } else { voices.append(run) }
        }
        let unit = Double(samples.count)/Double(classes.count)
        for (a,b) in zip(voices,voices.dropFirst()) {
            let proposed = Int(Double(a.last+b.first)*unit/2)
            let gap = b.first-a.last
            guard (a.tag != b.tag || gap >= 34), a.length >= 16, b.length >= 16 else { continue }
            let lo = max((cuts.last ?? 0)+7200,proposed-2700)
            let hi = min(samples.count-7200,proposed+2700)
            guard lo < hi else { continue }
            var best = Float.greatestFiniteMagnitude
            var cut = proposed
            for k in stride(from: lo,to: hi,by: 80) {
                let energy = samples[(k-240)..<(k+240)].reduce(Float(0)) { $0+$1*$1 }
                let scaled = energy*(1+Float(abs(k-proposed))/1500)
                if scaled < best { best = scaled; cut = k }
            }
            // Do not cut a loud vowel just because the network changed its label.
            let neighbourhood = samples[(cut-6400)..<(cut+6400)].reduce(Float(0)) { $0+$1*$1 }
            if best/480 < neighbourhood/12800*0.40 || gap >= 12 {
                cuts.append(cut)
            } else { uncertain = true }
            if cuts.count == 4 { break }
        }
    }
}
