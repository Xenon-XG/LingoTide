import Foundation
import CTinglan

enum LocalFailure: Error, LocalizedError, Equatable {
    case catalog, incompatible, missing(String), damaged(String), network, disk, unsafeFile
    case audio, engine, model(String), translate, splitInvalid, routeChanged, interrupted, permission
    case notPrepared, overload, thermal, timeOut
    var errorDescription: String? {
        switch self {
        case .catalog: return "模型清单异常，请重新安装听澜。"
        case .incompatible: return "模型版本和推理引擎不兼容，请更新听澜。"
        case .missing(let name): return "还缺少 \(name)，请补齐离线文件。"
        case .damaged(let name): return "\(name) 校验失败，请修复离线文件。"
        case .unsafeFile: return "文件格式或来源不符合清单，未导入。"
        case .network: return "下载未完成。请检查网络，或导入已下载的模型文件夹。已校验的文件可继续使用。"
        case .disk: return "储存空间不足或文件不可写。请解锁手机并预留 1 GB 空间。"
        case .audio: return "无法打开这个输入。请检查设备，重新试麦。"
        case .engine: return "本地推理未完成。请检查设备内存并重试。"
        case .model(let name): return "无法加载 \(name)。请重新校验离线包。"
        case .translate: return "本句未能翻译，请核对原文。"
        case .splitInvalid: return "两个输入尚未通过独立性测试，请分别试麦，或选择单路。"
        case .routeChanged: return "音频设备已变化。为避免语言对调已暂停，请重新试麦。"
        case .interrupted: return "音频被占用，已暂停。中断结束后可继续。"
        case .permission: return "需要麦克风权限，请在系统设置中允许访问。"
        case .notPrepared: return "请完成会前检查。"
        case .overload: return "设备处理不及，存在字幕缺口。请暂停片刻再继续。"
        case .thermal: return "设备温度过高，已自动暂停。待降温后再继续。"
        case .timeOut: return "没有收到有效音频。请重新连接输入并试麦。"
        }
    }
}

struct ModelAsset: Codable, Equatable, Sendable, Identifiable {
    let file: String
    let url: URL
    let size: Int64
    let sha256: String
    let role: String
    var id: String { file }
    var label: String {
        switch role {
        case "asr": return "多语语音识别"
        case "speaker": return "匿名说话人区分"
        case "vad": return "语音分段"
        case "turn": return "换人与重叠检测"
        case "zh-en": return "中文译英语"
        case "en-zh": return "英语译中文"
        case "ja-en": return "日语译英语"
        case "en-ja": return "英语译日语"
        case "tl-en": return "菲律宾语译英语"
        case "en-tl": return "英语译菲律宾语"
        case "fil": return "菲律宾语语音识别"
        default: return "模型文件"
        }
    }
}
struct ModelCatalog: Codable, Sendable {
    let version: String
    let runtime: String
    let assets: [ModelAsset]
    var byteCount: Int64 { assets.reduce(0) { $0 + $1.size } }
    static let expected: Set<String> = [
        "sensevoice.onnx", "tokens.txt", "campplus.onnx", "silero_vad.onnx", "segment.onnx",
        "zh-en-enc.onnx", "zh-en-dec.onnx", "zh-en-source.spm", "zh-en-vocab.json",
        "en-zh-enc.onnx", "en-zh-dec.onnx", "en-zh-source.spm", "en-zh-vocab.json"
    ]
    static let shared: Set<String> = ["sensevoice.onnx","tokens.txt","campplus.onnx","silero_vad.onnx","segment.onnx"]
    var additional: [String:[ModelAsset]]? = nil

    static func translationFiles(_ pair: MeetingPair) -> Set<String> {
        var names = Set(pair.languages.flatMap { source in
            ["enc.onnx","dec.onnx","source.spm","vocab.json"].map { pair.prefix(source) + "-" + $0 }
        })
        if pair == .tagalogEnglish { names.formUnion(["fil.onnx","fil-tokens.txt"]) }
        return names
    }
    private static func valid(_ rows:[ModelAsset],expected files:Set<String>) -> Bool {
        rows.count == files.count && Set(rows.map(\.file)) == files &&
            rows.allSatisfy { asset in
                asset.size > 0 && asset.size < 300_000_000 &&
                asset.sha256.utf8.count == 64 && asset.sha256.allSatisfy(\.isHexDigit) &&
                ["github.com","huggingface.co"].contains(asset.url.host ?? "") &&
                approved(asset.url)
            }
    }
    // Optional packs share the five speech files. A missing optional pack
    // does not make the default pair unavailable.
    func selected(_ pair: MeetingPair) throws -> Self {
        if pair == .chineseEnglish { return self }
        guard let rows = additional?[pair.rawValue],
              Self.valid(rows,expected: Self.translationFiles(pair)),
              rows.allSatisfy({ item in
                  if item.role == "fil" { return pair == .tagalogEnglish && ["fil.onnx","fil-tokens.txt"].contains(item.file) }
                  return pair.languages.contains { pair.prefix($0) == item.role && item.file.hasPrefix(item.role+"-") }
              }) else {
            throw LocalFailure.catalog
        }
        let common = assets.filter { Self.shared.contains($0.file) }
        guard Self.valid(common,expected:Self.shared) else { throw LocalFailure.catalog }
        return Self(version:version,runtime:runtime,assets:common+rows)
    }
    // Only called on the catalog shipped with this build. Imported media cannot
    // supply a manifest, override URLs or change the required SHA-256 values.
    static func load(_ url: URL) throws -> Self {
        guard let catalog = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: url)),
              valid(catalog.assets,expected:expected) else { throw LocalFailure.catalog }
        guard catalog.runtime == String(cString: tl_runtime_version()), catalog.version == "1.0.0" else {
            throw LocalFailure.incompatible
        }
        return catalog
    }
    static func approved(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return ["github.com","release-assets.githubusercontent.com","objects.githubusercontent.com",
                "huggingface.co","cdn-lfs.huggingface.co","cdn-lfs-us-1.huggingface.co",
                "cdn-lfs.hf.co","cdn-lfs-us-1.hf.co","cas-bridge.xethub.hf.co",
                "us.aws.cdn.hf.co"].contains(host) ||
                host.hasSuffix(".cdn.hf.co") || host.hasSuffix(".xethub.hf.co")
    }
}

struct AssetReport: Equatable, Sendable {
    var present: Set<String> = []
    var damaged: Set<String> = []
    func ready(for catalog: ModelCatalog) -> Bool {
        !catalog.assets.isEmpty && damaged.isEmpty && present == Set(catalog.assets.map(\.file))
    }
    func installedBytes(_ catalog: ModelCatalog) -> Int64 {
        catalog.assets.filter { present.contains($0.file) }.reduce(0) { $0 + $1.size }
    }
}

struct LocalStore: Sendable {
    let root: URL
    let catalog: ModelCatalog
    var folder: URL { root.appendingPathComponent("bundle-\(catalog.version)", isDirectory: true) }
    func target(_ asset: ModelAsset) -> URL { folder.appendingPathComponent(asset.file) }
    private var fs: FileManager { .default }

    static func digest(_ file: URL) throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard file.isFileURL, tl_sha256(file.path, &bytes) == 1 else { throw LocalFailure.unsafeFile }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
    func validate(_ file: URL, _ asset: ModelAsset) throws {
        guard file.isFileURL, let attr = try? fs.attributesOfItem(atPath: file.path),
              attr[.type] as? FileAttributeType == .typeRegular else { throw LocalFailure.unsafeFile }
        guard (attr[.size] as? NSNumber)?.int64Value == asset.size,
              try Self.digest(file) == asset.sha256 else { throw LocalFailure.damaged(asset.label) }
    }
    func inspect() throws -> AssetReport {
        var report = AssetReport()
        for asset in catalog.assets {
            try Task.checkCancellation()
            guard fs.fileExists(atPath: target(asset).path) else { continue }
            do { try validate(target(asset),asset); report.present.insert(asset.file) }
            catch { report.damaged.insert(asset.file) }
        }
        return report
    }
    func requireReady() throws {
        let report = try inspect()
        for asset in catalog.assets where !report.present.contains(asset.file) {
            throw report.damaged.contains(asset.file) ? LocalFailure.damaged(asset.label) : LocalFailure.missing(asset.label)
        }
        guard report.ready(for: catalog) else { throw LocalFailure.catalog }
    }
    func prepare() throws {
        do {
            try fs.createDirectory(at: folder, withIntermediateDirectories: true)
            #if os(iOS)
            var dir = root
            var settings = URLResourceValues()
            settings.isExcludedFromBackup = true
            try dir.setResourceValues(settings)
            try fs.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: folder.path)
            #endif
            // Staging files may survive termination during a copy. No VM maps
            // point here. Only our random staging namespace is eligible.
            for item in try fs.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                where item.lastPathComponent.hasPrefix(".staging-") { try? fs.removeItem(at: item) }
        } catch { throw LocalFailure.disk }
    }
    // The temporary copy lives on the destination volume. A verified copy is
    // atomically renamed into place. A failed repair leaves old bytes intact.
    func install(_ source: URL, as asset: ModelAsset) throws {
        guard catalog.assets.contains(asset), asset.file == (asset.file as NSString).lastPathComponent,
              asset.file != "..", asset.file != ".", source.isFileURL,
              let info = try? fs.attributesOfItem(atPath: source.path),
              info[.type] as? FileAttributeType == .typeRegular else { throw LocalFailure.unsafeFile }
        guard (info[.size] as? NSNumber)?.int64Value == asset.size else { throw LocalFailure.damaged(asset.label) }
        let staging = folder.appendingPathComponent(".staging-\(UUID().uuidString)")
        defer { try? fs.removeItem(at: staging) }
        do {
            try fs.copyItem(at: source,to: staging)
            #if os(iOS)
            try fs.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: staging.path)
            #endif
        } catch { throw LocalFailure.disk }
        try Task.checkCancellation()
        try validate(staging,asset)
        try Task.checkCancellation()
        guard rename(staging.path, target(asset).path) == 0 else { throw LocalFailure.disk }
    }
    func delete() throws {
        // The caller supplies an app-private directory dedicated to this pack.
        guard root.isFileURL, root.pathComponents.count >= 3, root.lastPathComponent == "TinglanModels" else {
            throw LocalFailure.unsafeFile
        }
        guard fs.fileExists(atPath:folder.path) else { return }
        guard (try fs.attributesOfItem(atPath:folder.path)[.type] as? FileAttributeType) == .typeDirectory else {
            throw LocalFailure.unsafeFile
        }
        let selected = Set(catalog.assets.map(\.file))
        let all = MeetingPair.allCases.reduce(into:Set<String>()) { $0.formUnion(ModelCatalog.translationFiles($1)) }
        let otherPairExists = all.subtracting(selected).contains { fs.fileExists(atPath:folder.appendingPathComponent($0).path) }
        for asset in catalog.assets {
            guard !otherPairExists || !ModelCatalog.shared.contains(asset.file) else { continue }
            let path = target(asset)
            guard path.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
                  asset.file == (asset.file as NSString).lastPathComponent, ![".",".."].contains(asset.file) else {
                throw LocalFailure.unsafeFile
            }
            if fs.fileExists(atPath:path.path) { try fs.removeItem(at:path) }
        }
        if try fs.contentsOfDirectory(atPath:folder.path).isEmpty { try fs.removeItem(at:folder) }
        if try fs.contentsOfDirectory(atPath:root.path).isEmpty { try fs.removeItem(at:root) }
    }
}
