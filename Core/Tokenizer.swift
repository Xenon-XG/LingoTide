import Foundation

// Read ModelProto.pieces only. The pinned OPUS source vocabularies use
// unigram scores, NFKC, whitespace collapse and a leading U+2581. Never decode
// a SentencePiece ID as a Marian ID: Marian has a separate shared vocabulary.
private struct ProtoReader {
    let bytes: [UInt8]
    var index: Int
    let limit: Int
    mutating func number() throws -> Int {
        var n = 0
        for shift in stride(from: 0, through: 56, by: 7) {
            guard index < limit else { throw LocalFailure.catalog }
            let byte = bytes[index]
            index += 1
            n |= Int(byte & 127) << shift
            if byte < 128 { return n }
        }
        throw LocalFailure.catalog
    }
    mutating func take(_ n: Int) throws -> Range<Int> {
        guard n >= 0, n <= limit-index else { throw LocalFailure.catalog }
        defer { index += n }
        return index..<(index+n)
    }
    mutating func skip(_ wire: Int) throws {
        switch wire {
        case 0: _ = try number()
        case 1: _ = try take(8)
        case 2: let len = try number(); _ = try take(len)
        case 5: _ = try take(4)
        default: throw LocalFailure.catalog
        }
    }
    mutating func piece() throws -> (String,Float)? {
        var text = "", score: Float = 0, type = 1
        while index < limit {
            let tag = try number()
            switch tag {
            case 10:
                let length = try number()
                let range = try take(length)
                text = String(decoding: bytes[range], as: UTF8.self)
            case 21:
                let r = try take(4)
                var value: UInt32 = 0
                for (shift,byte) in bytes[r].enumerated() { value |= UInt32(byte) << (8*shift) }
                score = Float(bitPattern: value)
            case 24: type = try number()
            default: try skip(tag & 7)
            }
        }
        return type == 1 && !text.isEmpty && score.isFinite ? (text,score) : nil
    }
}

struct UnigramTokenizer {
    private struct Piece {
        let id: Int64
        let score: Float
    }
    private let simplifiedChinese: Bool
    var size: Int { vocabulary.count }
    private var entries: [String:Piece] = [:]
    private var vocabulary: [String]
    private var lengths: [Unicode.Scalar:Int] = [:]
    private var penalty: Float = -20
    init(language: Language, folder: URL, pair: MeetingPair = .chineseEnglish) throws {
        guard pair.languages.contains(language) else { throw LocalFailure.catalog }
        simplifiedChinese = pair.other(language) == .chinese
        let prefix = pair.prefix(language)
        let data = try Data(contentsOf: folder.appendingPathComponent(prefix+"-vocab.json"))
        let dictionary = try JSONDecoder().decode([String:Int64].self,from: data)
        guard dictionary["</s>"] == 0, dictionary["<unk>"] == 1, (30_000...80_000).contains(dictionary.count),
              dictionary["<pad>"] == Int64(dictionary.count-1),
              !simplifiedChinese || dictionary[">>cmn_Hans<<"] == 5 else { throw LocalFailure.catalog }
        vocabulary = [String](repeating:"",count:dictionary.count)
        for (token,id) in dictionary {
            guard id >= 0 && id < Int64(vocabulary.count) else { throw LocalFailure.catalog }
            vocabulary[Int(id)] = token
        }
        let spm = [UInt8](try Data(contentsOf: folder.appendingPathComponent(prefix+"-source.spm")))
        var parser = ProtoReader(bytes: spm,index: 0,limit: spm.count)
        entries.reserveCapacity(32000)
        while parser.index < parser.limit {
            let tag = try parser.number()
            guard tag == 10 else { try parser.skip(tag & 7); continue }
            let len = try parser.number()
            let range = try parser.take(len)
            var piece = ProtoReader(bytes: spm,index: range.lowerBound,limit: range.upperBound)
            if let (text, score) = try piece.piece(), let start = text.unicodeScalars.first {
                entries[text] = Piece(id: dictionary[text] ?? 1,score: score)
                lengths[start] = max(lengths[start] ?? 0,text.unicodeScalars.count)
                penalty = min(penalty,score-10)
            }
        }
        guard entries.count > 15_000 else { throw LocalFailure.catalog }
    }
    func encode(_ text: String) -> [Int64] {
        let normalized = text.precomposedStringWithCompatibilityMapping
            .split(whereSeparator: \.isWhitespace).joined(separator: "▁")
        guard !normalized.isEmpty else { return [0] }
        let input = Array(("▁"+normalized).unicodeScalars)
        let n = input.count
        var score = [Float](repeating: -.infinity,count: n+1)
        var back = [Int](repeating: 0,count: n+1)
        var choice = [Int64](repeating: 1,count: n+1)
        score[0] = 0
        for i in 0..<n {
            var prefix = ""
            var single = false
            for end in i..<min(n,i+(lengths[input[i]] ?? 1)) {
                prefix.unicodeScalars.append(input[end])
                guard let piece = entries[prefix] else { continue }
                single = single || i == end
                if score[i]+piece.score > score[end+1] {
                    score[end+1] = score[i]+piece.score
                    back[end+1] = i
                    choice[end+1] = piece.id
                }
            }
            if !single && score[i]+penalty > score[i+1] {
                score[i+1] = score[i]+penalty
                back[i+1] = i
                choice[i+1] = 1
            }
        }
        var path: [Int64] = [0]
        var cursor = n
        while cursor > 0 {
            if path.last != 1 || choice[cursor] != 1 { path.append(choice[cursor]) }
            cursor = back[cursor]
        }
        if simplifiedChinese { path.append(5) } // OPUS target tag >>cmn_Hans<<
        return path.reversed()
    }
    func decode(_ ids: ArraySlice<Int64>) -> String {
        ids.compactMap { id -> String? in
            guard id > 1, id < Int64(vocabulary.count-1) else { return nil }
            let word = vocabulary[Int(id)]
            return word.hasPrefix(">>") && word.hasSuffix("<<") ? nil : word
        }.joined().replacingOccurrences(of: "▁",with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
