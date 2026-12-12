import Foundation

struct SpeakerMatch: Equatable {
    var number: Int?
    var uncertain: Bool
    static let unknown = SpeakerMatch(number: nil, uncertain: true)
}

struct SpeakerBank {
    private struct Entry {
        var center: [Float]
        var count = 1
        var tentative = false
    }
    private var people: [Entry] = []
    var count: Int { people.count }
    static func similarity(_ a: [Float],_ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return -1 }
        var dot: Float = 0
        for i in a.indices { dot += a[i]*b[i] }
        return max(-1,min(1,dot))
    }
    mutating func assign(_ vector: [Float], seconds: Double, clean: Bool) -> SpeakerMatch {
        guard vector.count == 192, vector.allSatisfy(\.isFinite), seconds >= 0.55,
              Self.similarity(vector,vector) > 0.96 else { return .unknown }
        let ranked = people.enumerated().map { ($0.offset,Self.similarity(vector,$0.element.center)) }
            .sorted { $0.1 > $1.1 }
        let best = ranked.first
        let margin = (best?.1 ?? 0)-(ranked.dropFirst().first?.1 ?? -1)
        if let (index,score) = best, score >= (seconds < 0.95 ? 0.48 : 0.42), margin >= 0.09 {
            // Similar voices can overlap at the edge of the matching band.
            // A provisional speaker needs a convincing second observation.
            let needsConfirmation = people[index].tentative && (score < 0.55 || seconds < 1.0)
            let uncertain = !clean || score < 0.54 || margin < 0.15 || seconds < 0.85 || needsConfirmation
            if !uncertain {
                // Never let a short interjection or overlap drift the prototype.
                let old = people[index]
                let alpha = Float(min(6,old.count))
                var center = zip(old.center,vector).map { $0*alpha+$1 }
                let norm = sqrt(center.reduce(Float(0)) { $0+$1*$1 })
                if norm > 0.001 {
                    for i in center.indices { center[i] /= norm }
                    people[index] = Entry(center: center,count: old.count+1)
                }
            }
            return SpeakerMatch(number: index+1,uncertain: uncertain)
        }
        let affinity = best?.1 ?? -1
        let provisional = affinity >= 0.31
        guard clean, seconds >= (provisional ? 1.45 : 1.04), people.count < 10,
              affinity < 0.415 else { return .unknown }
        // Bound unresolved clusters. A single noisy phrase should not exhaust
        // the room's speaker slots or revise previous finalized captions.
        if provisional && people.filter(\.tentative).count >= 2 { return .unknown }
        people.append(Entry(center: vector,tentative: provisional))
        return SpeakerMatch(number: people.count,uncertain: provisional)
    }
}

enum TurnBoundary {
    struct Analysis {
        var split: Int?
        var uncertain = false
    }
    // Two dissimilar edge embeddings propose a change. Only cut at a real
    // energy minimum confirmed by both a duration and a prominence check.
    static func inspect(_ samples: [Float], using model: AcousticRecognizing) throws -> Analysis {
        let n = samples.count
        guard n >= 36_800 else { return Analysis() }
        let width = min(19_200,(n-5200)/2)
        let left = try model.embedding(Array(samples[2200..<(2200+width)]))
        let right = try model.embedding(Array(samples[(n-2400-width)..<(n-2400)]))
        guard !left.isEmpty && !right.isEmpty else { return Analysis() }
        guard SpeakerBank.similarity(left,right) < 0.27 else { return Analysis() }
        let span = 800
        var energy: [Double] = [0]
        energy.reserveCapacity(n+1)
        var power = 0.0
        for x in samples { power += Double(x*x); energy.append(power) }
        var best = Double.infinity
        var middle = 0
        for i in stride(from: 13_600,to: n-13_600,by: 160) {
            let quiet = (energy[i+span/2]-energy[i-span/2])/Double(span)
            let l = (energy[i]-energy[i-12_800])/12_800
            let r = (energy[i+12_800]-energy[i])/12_800
            let ratio = quiet/max(1e-12,min(l,r))
            if ratio < best { best = ratio; middle = i }
        }
        guard best < 0.028, middle > 0 else { return Analysis(uncertain: true) }
        // Verify the candidate itself so a pause inside one voice is less
        // likely to win over the actual speaker change.
        let a = try model.embedding(Array(samples[max(0,middle-18_400)..<middle]))
        let b = try model.embedding(Array(samples[middle..<min(n,middle+18_400)]))
        return SpeakerBank.similarity(a,b) < 0.32 ? Analysis(split: middle) : Analysis(uncertain: true)
    }
}
