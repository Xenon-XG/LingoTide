import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TinglanCore
#else
@testable import Tinglan
#endif

final class AssetTests: XCTestCase {
    private var parent: URL!
    private var store: LocalStore!
    private var asset: ModelAsset!
    override func setUpWithError() throws {
        parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory: true)
        asset = ModelAsset(file: "tiny",url: URL(string:"https://huggingface.co/test")!,size: 3,
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",role: "asr")
        store = LocalStore(root: parent.appendingPathComponent("TinglanModels"),
            catalog: ModelCatalog(version: "1.0.0",runtime: "1.23.2",assets: [asset]))
        try store.prepare()
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: parent) }
    private func create(_ text: String) throws -> URL {
        let url = parent.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: url)
        return url
    }
    func testFolderImportWorksWithoutNetworkAndLeavesSourceAlone() async throws {
        let directory = parent.appendingPathComponent("UserFolder")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let external = directory.appendingPathComponent("tiny")
        try Data("abc".utf8).write(to:external)
        try Data("malicious replacement".utf8).write(to:directory.appendingPathComponent("Models.json"))
        let installer = ModelInstaller(store:store) { _,_ in
            XCTFail("import or complete cache made a request")
            throw LocalFailure.network
        }
        let imported = try await installer.perform(.folder(directory)) { _ in }
        XCTAssertTrue(imported.ready(for:store.catalog))
        let checked = try await installer.perform(.fetch) { _ in }
        XCTAssertEqual(checked,imported)
        let deleted = try await installer.perform(.erase) { _ in }
        XCTAssertFalse(deleted.ready(for:store.catalog))
        XCTAssertEqual(try Data(contentsOf:external),Data("abc".utf8))
    }
    func testCorruptFolderCannotOverrideManifestEvenWithSameLength() async throws {
        try Data("def".utf8).write(to:parent.appendingPathComponent("tiny"))
        let installer = ModelInstaller(store:store)
        do {
            _ = try await installer.perform(.folder(parent)) { _ in }
            XCTFail("corrupt import was accepted")
        } catch { XCTAssertEqual(error as? LocalFailure,.damaged(asset.label)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath:store.target(asset).path))
    }
    func testCancellationDuringTransferDoesNotCommit() async throws {
        let external = try create("abc")
        let installer = ModelInstaller(store:store) { _,progress in
            progress(2)
            withUnsafeCurrentTask { $0?.cancel() }
            return external
        }
        let job = Task { try await installer.perform(.fetch) { _ in } }
        do { _ = try await job.value; XCTFail("cancelled transfer committed") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath:store.target(asset).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:external.path))
        let check = try await installer.perform(.check) { _ in }
        XCTAssertFalse(check.ready(for:store.catalog))
    }
    func testInterruptedDownloadResumesWithMissingFilesOnly() async throws {
        let second = ModelAsset(file:"other",url:asset.url,size:asset.size,sha256:asset.sha256,role:"vad")
        let disk = LocalStore(root:store.root,catalog:ModelCatalog(version:"1.0.0",runtime:"1.23.2",assets:[asset,second]))
        let download = try create("abc")
        let installer = ModelInstaller(store:disk) { asset,_ in
            if asset.file == "other" { throw LocalFailure.network }
            return download
        }
        do { _ = try await installer.perform(.fetch) { _ in }; XCTFail("expected loss of network") }
        catch { XCTAssertEqual(error as? LocalFailure,.network) }
        XCTAssertEqual(try disk.inspect().present,["tiny"])
        let remainder = try create("abc")
        let resumed = ModelInstaller(store:disk) { asset,_ in
            XCTAssertEqual(asset.file,"other")
            return remainder
        }
        let verified = try await resumed.perform(.fetch) { _ in }
        XCTAssertTrue(verified.ready(for:disk.catalog))
        XCTAssertEqual(verified.installedBytes(disk.catalog),6)
    }
    func testInvalidRuntimeAndModelVersionAreRejectedBeforeInference() throws {
        let catalog = ModelCatalog.expected.sorted().map {
            ModelAsset(file:$0,url:asset.url,size:asset.size,sha256:asset.sha256,role:"vad")
        }
        for (version,runtime) in [("9.0.1","1.23.2"),("1.0.0","never")] {
            let bytes = try JSONEncoder().encode(ModelCatalog(version:version,runtime:runtime,assets:catalog))
            let url = try create(String(decoding:bytes,as:UTF8.self))
            XCTAssertThrowsError(try ModelCatalog.load(url)) { XCTAssertEqual($0 as? LocalFailure,.incompatible) }
        }
    }
    func testTransferRejectsNonCatalogHostsBeforeTransport() async {
        let bad = ModelAsset(file:"tiny",url:URL(string:"https://example.invalid/a")!,
                             size:asset.size,sha256:asset.sha256,role:asset.role)
        do { _ = try await ModelTransfer(asset:bad) { _ in }.run(); XCTFail("accepted an untrusted URL") }
        catch { XCTAssertEqual(error as? LocalFailure,.unsafeFile) }
    }
    func testMissingThenInstalledThenDeleted() throws {
        XCTAssertThrowsError(try store.requireReady()) { XCTAssertEqual($0 as? LocalFailure,.missing(self.asset.label)) }
        try store.install(create("abc"),as: asset)
        try store.requireReady()
        XCTAssertEqual(try store.inspect().installedBytes(store.catalog),3)
        try store.delete()
        XCTAssertThrowsError(try store.requireReady())
        try store.delete()
    }
    func testSameSizeCorruptionDetected() throws {
        try Data("abd".utf8).write(to: store.target(asset))
        XCTAssertEqual(try store.inspect().damaged,["tiny"])
        XCTAssertThrowsError(try store.requireReady()) { XCTAssertEqual($0 as? LocalFailure,.damaged(self.asset.label)) }
        try store.install(create("abc"),as: asset)
        try store.requireReady()
    }
    func testInterruptedOrTamperedRepairPreservesGoodCopy() throws {
        try store.install(create("abc"),as: asset)
        for invalid in ["","ab","abd","abcX"] {
            XCTAssertThrowsError(try store.install(create(invalid),as: asset))
            try store.requireReady()
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.folder.path),["tiny"])
    }
    func testRejectLinksAndOtherArtifacts() throws {
        let link = parent.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link,withDestinationURL: create("abc"))
        XCTAssertThrowsError(try store.install(link,as: asset))
        let foreign = ModelAsset(file: "../tiny",url: asset.url,size: 3,sha256: asset.sha256,role: "asr")
        XCTAssertThrowsError(try store.install(create("abc"),as: foreign))
        XCTAssertThrowsError(try LocalStore(root: parent,catalog: store.catalog).delete())
    }
    func testCatalogCannotBeSuppliedByImport() throws {
        let invalid = try create(#"{"runtime":"1.23.2","version":"1.0.0","assets":[]}"#)
        XCTAssertThrowsError(try ModelCatalog.load(invalid))
    }
    func testOnlyHTTPSModelEndpoints() {
        for bad in ["http://github.com/file","https://github.com.example.org","https://example.org",
                    "https://name@github.com","https://huggingface.co:8443/a","file:///var/tmp/foo"] {
            XCTAssertFalse(ModelCatalog.approved(URL(string: bad)!))
        }
        for host in ["huggingface.co","github.com","release-assets.githubusercontent.com",
                     "us.aws.cdn.hf.co","cas-bridge.xethub.hf.co"] {
            XCTAssertTrue(ModelCatalog.approved(URL(string: "https://\(host)/a")!))
        }
    }
}
