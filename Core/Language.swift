import Foundation
import CTinglan

enum Language: Int32, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    case chinese = 3
    case english = 4
    var id: Int32 { rawValue }
    var title: String { self == .chinese ? "中文" : "英语" }
    var tag: String { self == .chinese ? "zh" : "en" }
    var target: Language { self == .chinese ? .english : .chinese }
    var pair: String { tag + "-" + target.tag }
}

enum Review: String, CaseIterable, Codable, Sendable, Hashable {
    case weak = "音量偏低"
    case clipped = "输入削波"
    case noisy = "底噪较大"
    case uncertain = "原文待核"
    case language = "语种待核"
    case mixed = "中英夹杂"
    case speaker = "说话人待核"
    case overlap = "可能同时讲话"
    case leak = "疑似串音"
    case unit = "请核对金额或单位"
    case date = "请核对星期"
    case translation = "译文待核"
    case number = "请核对数字"
    case boundary = "分段处请核对"
    case incomplete = "译文未完成"
    case gap = "音频有缺口"
}

struct Hypothesis: Equatable, Sendable {
    var text: String
    var detected: Language?
    var languageScore: Float = 1
    var tokenScore: Float = 1
    var weakestScore: Float = 1
    var event: Int32 = 24993
}
struct Direction: Equatable, Sendable {
    let source: Language
    let flags: Set<Review>
    static func resolve(_ hypothesis: Hypothesis, forced: Language?, previous: Language? = nil) -> Self {
        let text = hypothesis.text
        let han = text.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }.count
        let words = text.split { !($0.isASCII && $0.isLetter) }
        let latin = words.reduce(0) { $0+$1.count }
        var flags = Set<Review>()
        if han >= 1 && latin >= 2 { flags.insert(.mixed) }
        let strongScript: Language? = {
            if han >= 1 && (latin == 0 || han >= 2 && han >= words.count) { return .chinese }
            if han == 0 && latin > 0 { return .english }
            return nil
        }()
        let detected = hypothesis.detected
        if hypothesis.languageScore < 0.65 || detected == nil || (han == 0 && latin == 0) {
            flags.insert(.language)
        }
        if let forced, let strongScript, strongScript != forced { flags.insert(.language) }
        if let detected, let strongScript, strongScript != detected { flags.insert(.language) }
        if hypothesis.tokenScore < 0.76 || hypothesis.weakestScore < 0.39 || hypothesis.event != 24993 { flags.insert(.uncertain) }
        if DetailCheck.hasValues(text) {
            flags.insert(.number)
        }
        let source = forced ?? strongScript ?? detected ?? previous ?? .chinese
        return Direction(source: source, flags: flags)
    }
}


// Expand a short weekday for the translation tokenizer only. Keep the ASR
// original untouched. Do not consume the 一 of "两周一次" / "每周一共".
enum Weekdays {
    private static let names = ["monday","tuesday","wednesday","thursday","friday","saturday","sunday"]
    private static let han = Array("一二三四五六日")
    static func expand(_ text: String) -> String {
        var value = ""
        let chars = Array(text)
        for i in chars.indices {
            let c = chars[i]
            if c == "周", i+1 < chars.count, han.contains(chars[i+1]) || chars[i+1] == "天" {
                let after = i+2 < chars.count ? chars[i+2] : Character(" ")
                let before = i > 0 ? chars[i-1] : Character(" ")
                let duration = before.isNumber || before == "两" || before == "几"
                if !duration && !"共次个半起样度年堂节项".contains(after) && !after.isNumber {
                    value += "星期"
                    continue
                }
            }
            value.append(c)
        }
        return value
    }
    static func mentioned(_ text: String) -> Set<Int> {
        let value = expand(text).lowercased()
        let words = Set(value.split { !$0.isLetter }.map(String.init))
        var result = Set<Int>()
        for (i,ch) in han.enumerated() {
            if words.contains(names[i]) || words.contains(names[i]+"s") ||
                value.contains("星期"+String(ch)) || value.contains("礼拜"+String(ch)) { result.insert(i) }
        }
        if value.contains("星期天") || value.contains("礼拜天") { result.insert(6) }
        return result
    }
}

// Preserve source text and highlight disagreements rather than guessing an
// amount from context. Currencies are checked as families; "$" is ambiguous.
enum DetailCheck {
    private static func units(_ raw: String) -> Set<String> {
        let t = raw.lowercased().precomposedStringWithCompatibilityMapping
        let words = Set(t.split { !$0.isLetter }.map(String.init))
        var result: Set<String> = []
        if t.contains("$") || t.contains("美元") || t.contains("美金") ||
            !words.isDisjoint(with: ["dollar","dollars","usd"]) { result.insert("dollar") }
        if t.contains("人民币") || t.contains("元人民币") ||
            !words.isDisjoint(with: ["yuan","rmb","cny"]) { result.insert("yuan") }
        if t.contains("€") || t.contains("欧元") ||
            !words.isDisjoint(with: ["euro","euros","eur"]) { result.insert("euro") }
        if t.contains("£") || t.contains("英镑") ||
            !words.isDisjoint(with: ["gbp","pounds"]) { result.insert("gbp") }
        if t.contains("日元") || !words.isDisjoint(with: ["jpy","yen"]) { result.insert("yen") }
        if result.isEmpty && (t.contains("¥") || t.contains("元")) { result.insert("unspecified") }
        if t.contains("%") || t.contains("百分之") || words.contains("percent") || t.contains("per cent") { result.insert("percent") }
        return result
    }
    static func hasValues(_ text: String) -> Bool {
        if text.unicodeScalars.contains(where: CharacterSet.decimalDigits.contains) ||
            !units(text).isEmpty { return true }
        // “一下”、“一起” are common uses of 一 where no quantity is given.
        let simpler = text.replacingOccurrences(of:"一下",with:"").replacingOccurrences(of:"一起",with:"")
        if simpler.contains(where: { "零一二两三四五六七八九十百千万亿".contains($0) }) { return true }
        let words = simpler.lowercased().split { !$0.isLetter }
        let numbers: Set<Substring> = ["one","two","three","four","five","six","seven","eight","nine","ten",
                                     "eleven","twelve","fifteen","hundred","thousand","million","billion"]
        return words.contains(where: numbers.contains)
    }
    static func check(source: String, target: String) -> Set<Review> {
        guard !target.isEmpty else { return [.incomplete] }
        var issues = Set<Review>()
        if Weekdays.mentioned(source) != Weekdays.mentioned(target) { issues.formUnion([.date,.translation]) }
        let original = units(source)
        let translated = units(target)
        if !original.isEmpty || !translated.isEmpty {
            issues.insert(.number)
            if original != translated {
                issues.formUnion([.unit,.translation])
            }
        }
        // Compare only when both texts actually use decimal digits. A mismatch
        // is a review hint, including innocuous differences like 3 pm vs 15:00.
        func digits(_ s: String) -> String {
            String(s.precomposedStringWithCompatibilityMapping.unicodeScalars.filter(CharacterSet.decimalDigits.contains))
        }
        let before = digits(source), after = digits(target)
        if !before.isEmpty && !after.isEmpty && before != after { issues.formUnion([.number,.translation]) }
        if hasValues(target) { issues.insert(.number) }
        return issues
    }
}

struct Translation: Sendable, Equatable {
    var text: String
    var flags = Set<Review>()
}

protocol AcousticRecognizing: AnyObject {
    func transcribe(_ samples: [Float], lock: Language?) throws -> Hypothesis
    func embedding(_ samples: [Float]) throws -> [Float]
    func segments(_ samples: [Float]) throws -> [Int32]
}
extension AcousticRecognizing {
    func segments(_ samples: [Float]) throws -> [Int32] { [] }
}
protocol Translating: AnyObject {
    func translate(_ text: String, from: Language, beam: Int) throws -> Translation
}
protocol SpeechDetecting: AnyObject {
    func score(_ frame: [Float]) throws -> Float
    func reset()
}

final class VoiceDetector: SpeechDetecting {
    private let handle: OpaquePointer
    init(at directory: URL) throws {
        guard let p = tl_detector_open(directory.path) else { throw LocalFailure.model("Silero VAD") }
        handle = p
    }
    func score(_ frame: [Float]) throws -> Float {
        guard frame.count == 512 else { throw LocalFailure.audio }
        let value = tl_detect(handle,frame)
        guard (0...1).contains(value) else { throw LocalFailure.engine }
        return value
    }
    func reset() { tl_detector_reset(handle) }
    deinit { tl_detector_close(handle) }
}

final class LocalAcoustics: AcousticRecognizing {
    private let handle: OpaquePointer
    init(at directory: URL) throws {
        guard let p = tl_recognizer_open(directory.path) else { throw LocalFailure.model("SenseVoiceSmall / CAM++") }
        handle = p
    }
    func transcribe(_ samples: [Float], lock: Language?) throws -> Hypothesis {
        guard samples.count >= 1600 && samples.count <= 256_000 else { throw LocalFailure.audio }
        var result = TLResult()
        let padded = samples+[Float](repeating: 0,count: min(1536,256000-samples.count))
        guard let raw = tl_recognize(handle,padded,Int32(padded.count),lock?.rawValue ?? 0,&result) else {
            throw LocalFailure.engine
        }
        let text = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return Hypothesis(text: text, detected: Language(rawValue: result.language), languageScore: result.languageScore,
                          tokenScore: result.tokenScore, weakestScore:result.weakestScore, event: result.event)
    }
    func embedding(_ samples: [Float]) throws -> [Float] {
        guard samples.count >= 6400 && samples.count <= 256_000 else { return [] }
        var embedding = [Float](repeating: 0, count: 192)
        guard tl_embedding(handle, samples, Int32(samples.count), &embedding) == 1 else { throw LocalFailure.engine }
        return embedding
    }
    func segments(_ samples: [Float]) throws -> [Int32] {
        guard samples.count >= 4800, samples.count <= 160_000 else { return [] }
        var frames = [Int32](repeating: 0, count: 620)
        let count = tl_segments(handle,samples,Int32(samples.count),&frames,620)
        guard count > 0 else { throw LocalFailure.engine }
        return Array(frames.prefix(Int(count)))
    }
    deinit { tl_recognizer_close(handle) }
}

private final class TranslationPair {
    let tokenizer: UnigramTokenizer
    private let handle: OpaquePointer
    init(_ lang: Language, at directory: URL) throws {
        tokenizer = try UnigramTokenizer(language: lang, folder: directory)
        guard let p = tl_translator_open(directory.path,lang.rawValue) else { throw LocalFailure.model("OPUS-MT") }
        handle = p
    }
    var optimized: Bool { tl_is_optimized(handle) == 1 }
    deinit { tl_translator_close(handle) }
    func run(_ text: String, beam: Int) throws -> Translation {
        let ids = tokenizer.encode(text)
        guard ids.count <= 256, ids.count > 1 else { throw LocalFailure.translate }
        var output = [Int64](repeating: 0, count: 96)
        var logP: Float = 0
        var finished: Int32 = 0
        let count = tl_translate(handle,ids,Int32(ids.count),&output,96,Int32(beam),&logP,&finished)
        guard count > 0 else { throw LocalFailure.translate }
        let decoded = tokenizer.decode(output.prefix(Int(count)))
        guard !decoded.isEmpty else { throw LocalFailure.translate }
        var flags = Set<Review>()
        if ids.contains(1) || logP < -1.45 { flags.insert(.translation) }
        if finished != 1 { flags.insert(.incomplete) }
        return Translation(text: decoded, flags: flags)
    }
}
final class LocalInterpreter: Translating {
    private let pairs: [Language:TranslationPair]
    var optimized: Bool { pairs.values.allSatisfy(\.optimized) }
    init(at directory: URL) throws {
        var result = [Language:TranslationPair]()
        for lang in Language.allCases {
            try Task.checkCancellation()
            result[lang] = try TranslationPair(lang, at: directory)
        }
        pairs = result
    }
    func translate(_ text: String, from: Language, beam: Int = 2) throws -> Translation {
        guard let pair = pairs[from] else { throw LocalFailure.translate }
        return try pair.run(from == .chinese ? Weekdays.expand(text) : text,beam: beam)
    }
}
