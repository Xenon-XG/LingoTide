import Foundation
import Dispatch

/// Per-meeting consent. No choice, text, waveform or speaker template goes to UserDefaults.
struct Retention: Codable, Equatable, Sendable {
    var text = false
    var audio = false
    var enabled: Bool { text || audio }
    var label: String {
        switch (text,audio) {
        case (true,true): return "字幕和原音"
        case (false,true): return "仅原音"
        case (true,false): return "仅字幕"
        default: return "不自动保存"
        }
    }
}

enum ArchiveError: Error, LocalizedError, Equatable {
    case unavailable, full, empty, missingText, missingSound, corrupt, remove, alreadyClosed
    var errorDescription: String? {
        switch self {
        case .unavailable: return "无法写入受保护的本机文件。请解锁后重试，或关闭本次留存。"
        case .full: return "本机空间不足。请释放空间后重试，或关闭本次留存。"
        case .empty: return "所选内容没有可保存的数据。请选择另一项，或清空本场。"
        case .missingText: return "没有可保存的字幕。可取消勾选字幕，仅保留已录原音。"
        case .missingSound: return "本次没有可保存的原音。可取消勾选原音，仅保留已有字幕。"
        case .corrupt: return "文件丢失或损坏，无法读取。可返回会议历史删除这条记录。"
        case .remove: return "没有完成删除。请解锁手机并重试。"
        case .alreadyClosed: return "本场记录已关闭。"
        }
    }
    static func describe(_ error: Error) -> String {
        if let issue = error as? ArchiveError { return issue.localizedDescription }
        let ns = error as NSError
        if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError) ||
            (ns.domain == NSPOSIXErrorDomain && ns.code == 28) { return ArchiveError.full.localizedDescription }
        return ArchiveError.unavailable.localizedDescription
    }
}

struct MeetingEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var created: Date
    var title: String
    var pair: MeetingPair
    var retained: Retention
    var channels: Int
    var schema = 1
    var frames = 0
    var audioFrames = 0
    var count = 0
    var audioDigest: String?
    var textDigest: String?
    var unfinished = true
    var partialAudio = false
    var partialText = false
    var damaged = false
    var duration: String { TimeLabel.format(frames / 16000) }
    var dateLabel: String { created.formatted(date: .numeric,time: .shortened) }
    var displayTitle: String { title.isEmpty ? pair.shortTitle + "会议" : title }
}

struct ArchivedMeeting: Sendable {
    let entry: MeetingEntry
    let captions: [Caption]
    let sound: URL?
    let soundFrames: Int
    let warnings: [String]
    func canSeek(_ row: Caption) -> Bool {
        sound != nil && !row.flags.contains(.gap) && row.start >= 0 && row.end > row.start && row.end <= soundFrames
    }
}

// Keep a canonical, seekable 16 kHz PCM WAV. No codec delay, no speech synthesis.
// Time zero is the first accepted frame after the user starts a meeting.
enum MeetingWAV {
    static let rate = 16_000
    static let headerBytes = 44
    static let maximumFrames = rate * 60 * 60 * 12
    static func header(frames: Int, channels: Int) -> Data {
        let bytes = frames * 2 * channels
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        put(UInt32(bytes + 36))
        data.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(channels))
        put(UInt32(rate)); put(UInt32(rate * 2 * channels))
        put(UInt16(2 * channels)); put(UInt16(16))
        data.append(contentsOf: "data".utf8)
        put(UInt32(bytes))
        return data
    }
    static func interleaved(_ input: [[Float]], channels: Int) throws -> Data {
        guard (1...2).contains(input.count), (1...2).contains(channels),
              let n = input.first?.count, n > 0, n <= 4096,
              input.allSatisfy({ $0.count == n }) else { throw ArchiveError.corrupt }
        var words = [Int16]()
        words.reserveCapacity(n*channels)
        for i in 0..<n {
            for c in 0..<channels {
                // If a pause changes the input count, keep the original WAV layout.
                let x = channels == 1 && input.count == 2 ? (input[0][i]+input[1][i])*0.5 :
                    input[min(c,input.count-1)][i]
                let bounded = x.isFinite ? max(-1,min(1,x)) : 0
                words.append(Int16((bounded*32767).rounded()).littleEndian)
            }
        }
        return words.withUnsafeBytes { Data($0) }
    }
}

struct MeetingLibrary: Sendable {
    typealias SpaceCheck = @Sendable (URL) throws -> Int64
    let root: URL
    let space: SpaceCheck
    private var fs: FileManager { .default }
    init(root: URL, space: @escaping SpaceCheck = { folder in
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: folder.path)
        guard let available = attributes[.systemFreeSize] as? NSNumber else { throw ArchiveError.unavailable }
        return available.int64Value
    }) {
        self.root = root
        self.space = space
    }
    static var device: Self? {
        guard let app = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask).first else { return nil }
        return Self(root:app.appendingPathComponent("TinglanHistory",isDirectory:true))
    }
    func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString,isDirectory:true) }
    private func ensureRoot() throws {
        guard root.isFileURL, root.lastPathComponent == "TinglanHistory", root.pathComponents.count >= 3,
              !root.pathComponents.contains(".."),!root.pathComponents.contains(".") else { throw ArchiveError.unavailable }
    }
    func requireSpace(audio: Bool,additionalBytes:Int = 0) throws {
        let minimum: Int64 = (audio ? 8_388_608 : 1_048_576) + Int64(additionalBytes)
        guard try space(root) >= minimum else { throw ArchiveError.full }
    }
    private func checkFolder(_ folder: URL) throws {
        let attributes = try fs.attributesOfItem(atPath: folder.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw ArchiveError.corrupt }
    }
    static func protect(_ path: URL) throws {
        #if os(iOS)
        // Also set on the parent directories before any content exists.
        // Replacement and modification can reset backup metadata, so reapply
        // on every atomic replacement and at track checkpoints.
        var url = path
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try url.setResourceValues(flags)
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:url.path)
        #endif
    }
    func prepare(_ entry: MeetingEntry) throws {
        try ensureRoot()
        guard entry.retained.enabled else { throw ArchiveError.empty }
        if !fs.fileExists(atPath: root.path) {
            try fs.createDirectory(at:root,withIntermediateDirectories:true)
        }
        try checkFolder(root)
        try Self.protect(root)
        try requireSpace(audio:entry.retained.audio)
        let folder = directory(entry.id)
        try fs.createDirectory(at:folder,withIntermediateDirectories:false)
        do {
            try Self.protect(folder)
            try write(entry)
        } catch {
            try? fs.removeItem(at:folder)
            throw error
        }
    }
    func write(_ entry: MeetingEntry) throws {
        let folder = directory(entry.id)
        try checkFolder(folder)
        let manifest = folder.appendingPathComponent("meeting.json")
        try Self.writeProtected(try JSONEncoder().encode(entry),to:manifest)
    }
    fileprivate static func writeProtected(_ data:Data,to file:URL) throws {
        #if os(iOS)
        try data.write(to:file,options:[.atomic,.completeFileProtection])
        #else
        try data.write(to:file,options:.atomic)
        #endif
        try Self.protect(file)
    }
    func newTrack(_ path: URL, initial: Data = Data()) throws -> FileHandle {
        var attrs: [FileAttributeKey:Any] = [.posixPermissions:0o600]
        #if os(iOS)
        attrs[.protectionKey] = FileProtectionType.complete
        #endif
        guard !fs.fileExists(atPath:path.path), fs.createFile(atPath:path.path,contents:initial,attributes:attrs)
        else { throw ArchiveError.unavailable }
        try Self.protect(path)
        let handle = try FileHandle(forWritingTo:path)
        try handle.seekToEnd()
        return handle
    }
    private func regularSize(_ file: URL, maximum: Int) throws -> Int {
        let attributes = try fs.attributesOfItem(atPath:file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue, size > 0, size <= maximum else {
            throw ArchiveError.corrupt
        }
        return size
    }
    private func metadata(_ id: UUID) throws -> MeetingEntry {
        let folder = directory(id)
        try checkFolder(folder)
        let file = folder.appendingPathComponent("meeting.json")
        _ = try regularSize(file,maximum:8192)
        let entry = try JSONDecoder().decode(MeetingEntry.self,from:Data(contentsOf:file))
        guard entry.schema == 1, entry.id == id, !entry.damaged, entry.title.utf8.count <= 768,
              entry.retained.enabled, (1...2).contains(entry.channels),
              (0...MeetingWAV.maximumFrames).contains(entry.audioFrames),
              (0...1_600_000_000_000).contains(entry.frames), (0...100000).contains(entry.count),
              entry.created.timeIntervalSince1970.isFinite,
              (0...32_503_680_000).contains(entry.created.timeIntervalSince1970) else { throw ArchiveError.corrupt }
        return entry
    }
    func list() throws -> [MeetingEntry] {
        try ensureRoot()
        guard fs.fileExists(atPath:root.path) else { return [] }
        try checkFolder(root)
        var entries = [MeetingEntry]()
        for folder in try fs.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) {
            try Task.checkCancellation()
            guard let id = UUID(uuidString:folder.lastPathComponent),id.uuidString == folder.lastPathComponent else { continue }
            do { entries.append(try metadata(id)) }
            catch {
                // Keep a removable entry even when the manifest was lost or damaged.
                let attributes = try? fs.attributesOfItem(atPath:folder.path)
                let date = attributes?[.creationDate] as? Date ?? .distantPast
                entries.append(MeetingEntry(id:id,created:date,title:"无法读取的会议",pair:.chineseEnglish,
                    retained:Retention(),channels:1,unfinished:false,damaged:true))
            }
        }
        return entries.sorted { $0.created > $1.created }
    }
    private func readCaptions(_ url: URL,entry: MeetingEntry) throws -> ([Caption],Bool) {
        _ = try regularSize(url,maximum:32*1024*1024)
        if !entry.unfinished { guard try LocalStore.digest(url) == entry.textDigest else { throw ArchiveError.corrupt } }
        let data = try Data(contentsOf:url)
        var seen = Set<UUID>()
        var rows = [Caption]()
        var lost = false
        for line in data.split(separator:0x0a) {
            try Task.checkCancellation()
            guard line.count <= 65536, var row = try? JSONDecoder().decode(Caption.self,from:Data(line)),
                  row.settled, row.start >= 0, row.end > row.start, row.end <= 1_600_000_000_000,
                  (0...31).contains(row.lane), row.speaker.map({ (1...100_000).contains($0) }) ?? true,
                  row.original.utf8.count <= 16_384,
                  (row.translated?.utf8.count ?? 0) <= 16_384, seen.insert(row.id).inserted,
                  entry.pair.languages.contains(row.source), row.target == entry.pair.other(row.source) else {
                if entry.unfinished { lost = true; continue }
                throw ArchiveError.corrupt
            }
            row.waiting = false
            rows.append(row)
            guard rows.count <= 100_000 else { throw ArchiveError.corrupt }
        }
        guard !rows.isEmpty,entry.unfinished || rows.count == entry.count else { throw ArchiveError.corrupt }
        rows.sort { ($0.start,$0.lane) < ($1.start,$1.lane) }
        return (rows,lost)
    }
    private func readSound(_ file: URL,entry: MeetingEntry) throws -> Int {
        let stride = entry.channels*2
        let bytes = try regularSize(file,maximum:MeetingWAV.headerBytes + stride*MeetingWAV.maximumFrames)
        let frames = (bytes-MeetingWAV.headerBytes)/stride
        guard frames > 0, bytes == MeetingWAV.headerBytes + frames*stride else { throw ArchiveError.corrupt }
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        let header = try handle.read(upToCount:44) ?? Data()
        let correct = MeetingWAV.header(frames:frames,channels:entry.channels)
        if entry.unfinished {
            // A process may have been killed between PCM writes and a checkpoint.
            // Repair length fields only on an unfinished, otherwise canonical PCM file.
            guard header.count == 44, header.prefix(4) == correct.prefix(4),
                  header[8..<40] == correct[8..<40] else { throw ArchiveError.corrupt }
            if header != correct {
                let update = try FileHandle(forWritingTo:file)
                defer { try? update.close() }
                try update.write(contentsOf:correct)
                try update.synchronize()
                try Self.protect(file)
            }
        } else {
            guard header == correct, frames == entry.audioFrames,
                  try LocalStore.digest(file) == entry.audioDigest else { throw ArchiveError.corrupt }
        }
        return frames
    }
    func open(_ id: UUID) throws -> ArchivedMeeting {
        try ensureRoot()
        try checkFolder(root)
        guard var entry = try? metadata(id) else { throw ArchiveError.corrupt }
        let folder = directory(id)
        var notes = [String]()
        var captions = [Caption]()
        var sound: URL?
        var audioFrames = 0
        if entry.unfinished { notes.append("上次未正常结束。仅显示可恢复的部分，末尾可能缺失，请核对内容。") }
        if entry.retained.text {
            do {
                let (rows,lost) = try readCaptions(folder.appendingPathComponent("captions.jsonl"),entry:entry)
                captions = rows
                if entry.partialText || lost { notes.append("部分字幕未能保存。") }
            } catch is CancellationError { throw CancellationError() }
            catch { notes.append("字幕缺失或校验失败。") }
        }
        if entry.retained.audio {
            let file = folder.appendingPathComponent("voice.wav")
            do {
                audioFrames = try readSound(file,entry:entry)
                sound = file
                if entry.partialAudio { notes.append("录音提前停止，仅可播放已保存的部分。") }
            } catch { notes.append("原音缺失、受保护或已损坏，无法播放。") }
        }
        if entry.unfinished {
            entry.frames = max(entry.frames,audioFrames,captions.map(\.end).max() ?? 0)
            entry.audioFrames = audioFrames
            entry.count = captions.count
        }
        return ArchivedMeeting(entry:entry,captions:captions,sound:sound,soundFrames:audioFrames,warnings:notes)
    }
    func delete(_ id: UUID) throws {
        try ensureRoot()
        try checkFolder(root)
        let folder = directory(id)
        do {
            // The name always comes from a parsed UUID, never a manifest path.
            // FileManager removes a directory symlink itself without following it.
            try fs.removeItem(at:folder)
        } catch { throw ArchiveError.remove }
    }
}

// A dedicated writer consumes bounded PCM batches off both the realtime tap
// and the UI actor. Stop the affected track on back-pressure rather than
// splicing two distant samples and silently breaking caption-to-audio seeks.
final class MeetingDraft: @unchecked Sendable {
    enum Issue: Sendable { case audio, text }
    typealias OnIssue = @Sendable (UUID,Issue) -> Void
    let id: UUID
    let plan: Retention
    private let store: MeetingLibrary
    private let issue: OnIssue
    private let io = DispatchQueue(label:"app.tinglan.history",qos:.utility)
    private let lock = NSLock()
    private var outstanding = 0
    private var stopped = false
    // Everything below is only read or mutated on io after initialization.
    private var entry: MeetingEntry
    private var sound: FileHandle?
    private var script: FileHandle?
    private var ids = Set<UUID>()
    private var textBytes = 0
    private var closed = false
    private var lastCheckpoint = 0
    private var audio: URL { store.directory(id).appendingPathComponent("voice.wav") }
    private var text: URL { store.directory(id).appendingPathComponent("captions.jsonl") }

    init(store: MeetingLibrary, plan: Retention, channels: Int, pair: MeetingPair,
         created: Date, issue: @escaping OnIssue = {_,_ in}) throws {
        guard plan.enabled, (1...2).contains(channels) else { throw ArchiveError.empty }
        let id = UUID()
        self.id = id
        self.store = store
        self.plan = plan
        self.issue = issue
        entry = MeetingEntry(id:id,created:created,title:"",pair:pair,retained:plan,channels:channels)
        try store.prepare(entry)
        do {
            if plan.audio { sound = try store.newTrack(audio,initial:MeetingWAV.header(frames:0,channels:channels)) }
            if plan.text { script = try store.newTrack(text) }
        } catch {
            try? sound?.close()
            try? script?.close()
            try? store.delete(id)
            throw error
        }
    }

    func appendPCM(_ input: [[Float]], at frame: Int) {
        guard plan.audio,let n = input.first?.count,n > 0 else { return }
        let queued: Bool = lock.withLock {
            guard !stopped else { return false }
            if outstanding + n > 64000 {
                stopped = true
                io.async { [self] in failAudio() }
                return false
            }
            outstanding += n
            return true
        }
        guard queued else { return }
        io.async { [self] in
            defer { lock.withLock { outstanding -= n } }
            guard !closed, let sound, !entry.partialAudio else { return }
            do {
                guard entry.audioFrames == frame, n <= MeetingWAV.maximumFrames - frame else { throw ArchiveError.full }
                let data = try MeetingWAV.interleaved(input,channels:entry.channels)
                try sound.write(contentsOf:data)
                entry.audioFrames += n
                entry.frames = max(entry.frames,entry.audioFrames)
                if entry.audioFrames-lastCheckpoint >= MeetingWAV.rate*2 {
                    try store.requireSpace(audio:true)
                    try syncHeader()
                    lastCheckpoint = entry.audioFrames
                }
            } catch { failAudio() }
        }
    }
    private func syncHeader() throws {
        guard let sound else { return }
        try sound.truncate(atOffset:UInt64(44 + entry.audioFrames*2*entry.channels))
        try sound.seek(toOffset:0)
        try sound.write(contentsOf:MeetingWAV.header(frames:entry.audioFrames,channels:entry.channels))
        try sound.seekToEnd()
        try sound.synchronize()
        try MeetingLibrary.protect(audio)
    }
    private func syncText() throws {
        guard let script else { return }
        try script.synchronize()
        try MeetingLibrary.protect(text)
    }
    private func failAudio() {
        guard !closed, !entry.partialAudio else { return }
        lock.withLock { stopped = true }
        entry.partialAudio = true
        try? syncHeader()
        try? sound?.close()
        sound = nil
        issue(id,.audio)
    }
    private func failText() {
        guard !closed,!entry.partialText else { return }
        entry.partialText = true
        try? script?.truncate(atOffset:UInt64(textBytes))
        try? MeetingLibrary.protect(text)
        try? script?.close()
        script = nil
        issue(id,.text)
    }
    func appendCaption(_ row: Caption) {
        guard plan.text, row.settled, !row.waiting else { return }
        io.async { [self] in
            guard !closed,let script,!ids.contains(row.id) else { return }
            do {
                if ids.count % 25 == 0 { try store.requireSpace(audio:false) }
                var saved = row
                saved.stable = ""  // live-only highlight, avoid a redundant copy
                var data = try JSONEncoder().encode(saved)
                data.append(0x0a)
                guard data.count <= 65536, ids.count < 100_000, textBytes+data.count <= 32*1024*1024 else {
                    throw ArchiveError.full
                }
                try script.write(contentsOf:data)
                textBytes += data.count
                ids.insert(row.id)
                entry.count = ids.count
                entry.frames = max(entry.frames,row.end)
            } catch { failText() }
        }
    }
    func checkpoint() {
        io.async { [self] in
            guard !closed else { return }
            do { try syncHeader() } catch { failAudio() }
            do { try syncText() } catch { failText() }
        }
    }
    private func perform<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            io.async { continuation.resume(with: Result { try body() }) }
        }
    }
    private func closeHandles() {
        lock.withLock { stopped = true }
        do { try syncHeader(); try sound?.close() } catch { failAudio() }
        do { try syncText(); try script?.close() } catch { failText() }
        sound = nil
        script = nil
    }
    // Called only after ingest and decoding have both drained. If the manifest
    // cannot be atomically committed, keep the open record for retry or discard.
    func save(title: String, frames: Int, keep: Retention, lateText:[Caption] = []) async throws -> MeetingEntry {
        try await perform { [self] in
            guard !closed else { throw ArchiveError.alreadyClosed }
            closeHandles()
            if keep.text && !lateText.isEmpty && entry.count == 0 {
                // The in-memory transcript includes retired rows, never probe audio.
                // A pre-enabled text track always takes precedence over this fallback.
                var payload = Data()
                var written = 0
                for row in lateText where row.settled && !row.waiting {
                    let line = try JSONEncoder().encode(row)
                    guard line.count <= 65_536, payload.count+line.count+1 <= 32*1024*1024 else { throw ArchiveError.full }
                    payload.append(line)
                    payload.append(0x0a)
                    written += 1
                }
                guard !payload.isEmpty, payload.count <= 32*1024*1024 else { throw ArchiveError.empty }
                // An explicit end-of-meeting choice is written atomically off
                // the main actor. A low-space error leaves memory available for retry.
                try store.requireSpace(audio:false,additionalBytes:payload.count)
                try MeetingLibrary.writeProtected(payload,to:text)
                entry.count = written
                textBytes = payload.count
            }
            // Never silently downgrade a requested two-track meeting.
            guard keep.enabled else { throw ArchiveError.empty }
            if keep.text && entry.count == 0 { throw keep.audio ? ArchiveError.missingText : ArchiveError.empty }
            if keep.audio && (!plan.audio || entry.audioFrames == 0) {
                throw keep.text ? ArchiveError.missingSound : ArchiveError.empty
            }
            var final = entry
            final.retained = keep
            final.title = String(title.trimmingCharacters(in:.whitespacesAndNewlines).prefix(60))
            guard final.title.utf8.count <= 768 else { throw ArchiveError.unavailable }
            final.frames = max(entry.frames,frames)
            final.partialText = final.retained.text && entry.partialText
            final.partialAudio = final.retained.audio && entry.partialAudio
            final.unfinished = false
            let fs = FileManager.default
            if final.retained.audio {
                let expected = 44 + entry.audioFrames*entry.channels*2
                let size = (try fs.attributesOfItem(atPath:audio.path)[.size] as? NSNumber)?.intValue
                guard size == expected else { throw ArchiveError.corrupt }
                let handle = try FileHandle(forReadingFrom:audio)
                defer { try? handle.close() }
                guard try handle.read(upToCount:44) == MeetingWAV.header(frames:entry.audioFrames,channels:entry.channels)
                    else { throw ArchiveError.corrupt }
                try MeetingLibrary.protect(audio)
                final.audioDigest = try LocalStore.digest(audio)
            } else { final.audioFrames = 0 }
            if final.retained.text {
                let size = (try fs.attributesOfItem(atPath:text.path)[.size] as? NSNumber)?.intValue
                guard size == textBytes else { throw ArchiveError.corrupt }
                try MeetingLibrary.protect(text)
                final.textDigest = try LocalStore.digest(text)
            } else { final.count = 0 }
            try store.requireSpace(audio:false)
            if !final.retained.audio && fs.fileExists(atPath:audio.path) {
                try fs.removeItem(at:audio)
                entry.audioFrames = 0
            }
            if !final.retained.text && fs.fileExists(atPath:text.path) {
                try fs.removeItem(at:text)
                entry.count = 0
            }
            try store.write(final)
            closed = true
            return final
        }
    }
    func discard() async throws {
        try await perform { [self] in
            guard !closed else { throw ArchiveError.alreadyClosed }
            closeHandles()
            try store.delete(id)
            closed = true
        }
    }
}
