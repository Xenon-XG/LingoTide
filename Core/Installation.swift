import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

/// This file is the only networking boundary. No transcript, sample, language
/// choice or meeting identifier enters any method here.
final class ModelTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    typealias Progress = @Sendable (Int64) -> Void
    private let asset: ModelAsset
    private let report: Progress
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<URL,Error>?
    private var cancelled = false
    private var lastBytes: Int64 = 0
    private let staging = FileManager.default.temporaryDirectory.appendingPathComponent("tl-\(UUID().uuidString)")
    private var ready = false
    private var failure: LocalFailure?
    init(asset: ModelAsset,report: @escaping Progress) {
        self.asset = asset
        self.report = report
    }
    func run() async throws -> URL {
        guard ModelCatalog.approved(asset.url) else { throw LocalFailure.unsafeFile }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = ModelTransport.shared.request(asset.url,for: self)
                lock.lock()
                self.task = task
                self.continuation = continuation
                let stop = cancelled
                lock.unlock()
                task.resume()
                if stop { task.cancel() }
            }
        } onCancel: { [self] in
            let active = lock.withLock {
                cancelled = true
                return task
            }
            active?.cancel()
        }
    }
    func urlSession(_ session: URLSession,task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, ModelCatalog.approved(url), request.httpMethod == "GET" else {
            failure = .unsafeFile
            completionHandler(nil)
            return
        }
        // A new request carries neither the referring URL nor application data.
        #if os(Linux)
        print("Model redirect host",url.host ?? "-")
        #endif
        completionHandler(URLRequest(url: url,cachePolicy: .reloadIgnoringLocalCacheData,timeoutInterval: 45))
    }
    func urlSession(_ session: URLSession,downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,totalBytesWritten: Int64,totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > asset.size || totalBytesExpectedToWrite > asset.size {
            failure = .damaged(asset.label)
            downloadTask.cancel()
        } else if totalBytesWritten-lastBytes > 262144 || totalBytesWritten == asset.size {
            lastBytes = totalBytesWritten
            report(totalBytesWritten)
        }
    }
    func urlSession(_ session: URLSession,downloadTask: URLSessionDownloadTask,didFinishDownloadingTo url: URL) {
        guard let response = downloadTask.response as? HTTPURLResponse,
              response.statusCode == 200, let endpoint = response.url, ModelCatalog.approved(endpoint) else {
            failure = failure ?? .network
            return
        }
        do {
            try FileManager.default.moveItem(at: url,to: staging)
            ready = true
        } catch { failure = .disk }
    }
    func urlSession(_ session: URLSession,task: URLSessionTask,didCompleteWithError error: Error?) {
        lock.lock()
        let completion = continuation
        let stop = cancelled
        self.task = nil
        continuation = nil
        lock.unlock()
        #if os(Linux)
        print("Model completion",asset.file,(task.response as? HTTPURLResponse)?.statusCode ?? 0,(error as NSError?)?.code ?? 0)
        #endif
        guard !stop, ready, error == nil, failure == nil else {
            try? FileManager.default.removeItem(at: staging)
            if stop { completion?.resume(throwing: CancellationError()) }
            else { completion?.resume(throwing: failure ?? LocalFailure.network) }
            return
        }
        completion?.resume(returning: staging)
    }
}

// One ephemeral, cookie-free session for the entire model catalog. It is
// initialized only by an explicit download. The dedicated serial delegate
// queue forwards events to their task; completed transfers are released.
private final class ModelTransport: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = ModelTransport()
    private let lock = NSLock()
    private var transfers = [Int:ModelTransfer]()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 1800
        #if os(iOS)
        config.waitsForConnectivity = false
        #endif
        return URLSession(configuration: config,delegate: self,delegateQueue: nil)
    }()
    func request(_ url: URL,for owner: ModelTransfer) -> URLSessionDownloadTask {
        lock.withLock {
            let task = session.downloadTask(with: url)
            transfers[task.taskIdentifier] = owner
            return task
        }
    }
    private func lookup(_ task: URLSessionTask) -> ModelTransfer? {
        lock.withLock { transfers[task.taskIdentifier] }
    }
    func urlSession(_ session: URLSession,task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let transfer = lookup(task) else { completionHandler(nil); return }
        transfer.urlSession(session,task: task,willPerformHTTPRedirection: response,
                            newRequest: request,completionHandler: completionHandler)
    }
    func urlSession(_ session: URLSession,downloadTask: URLSessionDownloadTask,
                    didWriteData n: Int64,totalBytesWritten written: Int64,totalBytesExpectedToWrite size: Int64) {
        lookup(downloadTask)?.urlSession(session,downloadTask: downloadTask,didWriteData: n,
                                         totalBytesWritten: written,totalBytesExpectedToWrite: size)
    }
    func urlSession(_ session: URLSession,downloadTask: URLSessionDownloadTask,didFinishDownloadingTo url: URL) {
        lookup(downloadTask)?.urlSession(session,downloadTask: downloadTask,didFinishDownloadingTo: url)
    }
    func urlSession(_ session: URLSession,task: URLSessionTask,didCompleteWithError error: Error?) {
        let transfer = lock.withLock { transfers.removeValue(forKey: task.taskIdentifier) }
        transfer?.urlSession(session,task: task,didCompleteWithError: error)
    }
}

struct PackProgress: Equatable, Sendable {
    var received: Int64
    var total: Int64
    var label: String
    var fraction: Double { total > 0 ? min(1,Double(received)/Double(total)) : 0 }
}
enum InstallAction: Equatable, Sendable {
    case check, fetch, folder(URL), erase
}
actor ModelInstaller {
    typealias Report = @Sendable (PackProgress) -> Void
    typealias Fetch = @Sendable (ModelAsset,@escaping ModelTransfer.Progress) async throws -> URL
    let store: LocalStore
    private let fetch: Fetch
    private var busy = false
    init(store: LocalStore,fetch: @escaping Fetch = { asset,report in try await ModelTransfer(asset: asset,report: report).run() }) {
        self.store = store
        self.fetch = fetch
    }
    func perform(_ action: InstallAction,progress: @escaping Report) async throws -> AssetReport {
        guard !busy else { throw LocalFailure.notPrepared }
        busy = true
        defer { busy = false }
        if action == .erase { try store.delete(); return try store.inspect() }
        var report = try store.inspect()
        if action == .check || report.ready(for: store.catalog) { return report }
        try store.prepare()
        let total = store.catalog.byteCount
        for asset in store.catalog.assets where !report.present.contains(asset.file) {
            try Task.checkCancellation()
            let offset = report.installedBytes(store.catalog)
            progress(PackProgress(received: offset,total: total,label: asset.label))
            switch action {
            case .fetch:
                // Transport returns a private temporary file, never a user file.
                let url = try await fetch(asset) { n in
                    progress(PackProgress(received: offset+n,total: total,label: asset.label))
                }
                defer { try? FileManager.default.removeItem(at: url) }
                try Task.checkCancellation()
                try store.install(url, as: asset)
            case .folder(let directory):
                let url = directory.appendingPathComponent(asset.file)
                guard FileManager.default.fileExists(atPath: url.path) else { throw LocalFailure.missing(asset.label) }
                try store.install(url,as: asset)
            case .check, .erase: throw LocalFailure.notPrepared
            }
            report.damaged.remove(asset.file)
            report.present.insert(asset.file)
            progress(PackProgress(received: offset+asset.size,total: total,label: asset.label))
        }
        return try store.inspect()
    }
}

@Observable @MainActor
final class PackController {
    private let base: LocalStore?
    private(set) var store: LocalStore?
    private(set) var pair: MeetingPair = .chineseEnglish
    private(set) var progress: PackProgress?
    private(set) var action: InstallAction?
    private(set) var report = AssetReport()
    private(set) var message: String?
    private(set) var checked = false
    private(set) var cancelled = false
    @ObservationIgnored private var installer: ModelInstaller?
    @ObservationIgnored private var job: Task<Void,Never>?
    @ObservationIgnored private var version = 0
    var ready: Bool { store.map { report.ready(for: $0.catalog) && action == nil } ?? false }
    var canCancel: Bool {
        switch action { case .fetch, .folder: return true; default: return false }
    }
    var installed: Int64 { store.map { report.installedBytes($0.catalog) } ?? 0 }
    var total: Int64 { store?.catalog.byteCount ?? 0 }
    var status: String {
        if store == nil { return "清单不可用" }
        if action == .check { return "正在校验" }
        if action == .erase { return "正在删除" }
        if action != nil { return cancelled ? "正在停止" : "正在准备" }
        if !checked { return "待检查" }
        if !report.damaged.isEmpty { return "需要修复" }
        if ready { return "离线可用" }
        return installed == 0 ? "未下载" : "未完成"
    }
    init(store: LocalStore?) {
        self.base = store
        self.store = store
        installer = store.map { ModelInstaller(store: $0) }
        if store == nil { message = LocalFailure.catalog.localizedDescription }
    }
    func supports(_ pair:MeetingPair) -> Bool { (try? base?.catalog.selected(pair)) != nil }
    var sharedBytes:Int64 {
        base?.catalog.assets.filter { ModelCatalog.shared.contains($0.file) }.reduce(Int64(0)) { $0 + $1.size } ?? 0
    }
    func uniqueBytes(_ pair:MeetingPair) -> Int64 {
        guard let base,let plan = try? base.catalog.selected(pair) else { return 0 }
        return plan.byteCount-sharedBytes
    }
    var roles:[String] {
        var values = [String]()
        for file in store?.catalog.assets ?? [] where !values.contains(file.role) { values.append(file.role) }
        return values
    }
    func change(_ next: MeetingPair) {
        guard action == nil,next != pair,let base,let selected = try? base.catalog.selected(next) else { return }
        let modelStore = LocalStore(root:base.root,catalog:selected)
        store = modelStore
        installer = ModelInstaller(store:modelStore)
        report = AssetReport()
        checked = false
        pair = next
        execute(.check)
    }
    var needed: Int64 { max(0,total-installed) }
    func execute(_ operation: InstallAction) {
        guard let installer, action == nil else { return }
        action = operation
        message = nil
        progress = nil
        cancelled = false
        version += 1
        let token = version
        job = Task { [weak self] in
            guard let self else { return }
            #if os(iOS)
            var scoped: URL?
            if case .folder(let url) = operation, url.startAccessingSecurityScopedResource() { scoped = url }
            defer { scoped?.stopAccessingSecurityScopedResource() }
            #endif
            do {
                let value = try await installer.perform(operation) { [weak self] value in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.version == token,self.action != nil else { return }
                        self.progress = value
                    }
                }
                self.report = value
            } catch {
                let failure = error
                // Do not inherit cancellation into the post-cancel integrity check.
                let after = await Task.detached { try? await installer.perform(.check) { _ in } }.value
                self.report = after ?? AssetReport()
                if failure is CancellationError { self.message = "已停止，已校验的文件会保留。" }
                else { self.message = (failure as? LocalFailure ?? .disk).localizedDescription }
            }
            self.checked = true
            self.action = nil
            self.job = nil
            self.progress = nil
        }
    }
    func stop() { if canCancel { cancelled = true; job?.cancel() } }
    func failedImport() { message = "无法读取该文件夹。请选择本机上包含全部模型文件的文件夹。" }
}
