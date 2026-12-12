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


extension AssetTests {
    private func tinyLanguagePacks() -> ModelCatalog {
        func rows(_ paths:Set<String>) -> [ModelAsset] {
            paths.sorted().map { name in
                let role = name.hasPrefix("fil") ? "fil" :
                    ModelCatalog.shared.contains(name) ? "asr" : String(name.prefix(5))
                return ModelAsset(file:name,url:asset.url,size:asset.size,sha256:asset.sha256,role:role)
            }
        }
        return ModelCatalog(version:"1.0.0",runtime:"1.23.2",assets:rows(ModelCatalog.expected),additional:[
            "ja-en":rows(ModelCatalog.translationFiles(.japaneseEnglish)),
            "tl-en":rows(ModelCatalog.translationFiles(.tagalogEnglish))])
    }
    func testDefaultAndTwoOptionalPacksAreIndependent() throws {
        let base = tinyLanguagePacks()
        let folders = try MeetingPair.allCases.map { LocalStore(root:store.root,catalog:try base.selected($0)) }
        let standard = folders[0]
        let japan = folders[1]
        let philippines = folders[2]
        XCTAssertEqual(standard.catalog.assets.count,13)
        XCTAssertEqual(japan.catalog.assets.count,13)
        XCTAssertEqual(philippines.catalog.assets.count,15)
        XCTAssertTrue(standard.catalog.assets.allSatisfy { !["ja-en","en-ja","tl-en","en-tl","fil"].contains($0.role) })
        let input = try create("abc")
        for a in standard.catalog.assets { try standard.install(input,as:a) }
        try standard.requireReady()
        XCTAssertEqual(try japan.inspect().present,ModelCatalog.shared)
        XCTAssertEqual(try philippines.inspect().present,ModelCatalog.shared)
        XCTAssertThrowsError(try japan.requireReady())
        for pack in [japan,philippines] {
            for item in pack.catalog.assets where !ModelCatalog.shared.contains(item.file) { try pack.install(input,as:item) }
            try pack.requireReady()
        }
        let tagalog = try XCTUnwrap(philippines.catalog.assets.first { $0.file == "fil.onnx" })
        try Data("abx".utf8).write(to:philippines.target(tagalog))
        XCTAssertEqual(try philippines.inspect().damaged,["fil.onnx"])
        try standard.requireReady()
        try japan.requireReady()
        try philippines.install(input,as:tagalog)
        try japan.delete()
        try standard.requireReady()
        try philippines.requireReady()
        XCTAssertEqual(try japan.inspect().present,ModelCatalog.shared)
        try standard.delete()
        try philippines.requireReady()
        try philippines.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath:standard.folder.path))
    }
    func testBadOptionalManifestCannotReplaceSharedOrBreakDefault() throws {
        var catalog = tinyLanguagePacks()
        catalog.additional?["ja-en"] = Array(catalog.assets.prefix(8))
        XCTAssertThrowsError(try catalog.selected(.japaneseEnglish))
        XCTAssertEqual(try catalog.selected(.chineseEnglish).assets.count,13)
        XCTAssertEqual(try catalog.selected(.tagalogEnglish).assets.count,15)
        let unknown = ModelAsset(file:"fil.onnx",url:URL(string:"https://untrusted.invalid/file")!,
            size:asset.size,sha256:asset.sha256,role:"fil")
        let replacement = try XCTUnwrap(catalog.additional?["tl-en"]).map { $0.file == unknown.file ? unknown : $0 }
        catalog.additional?["tl-en"] = replacement
        XCTAssertThrowsError(try catalog.selected(.tagalogEnglish))
    }
    func testDefaultInstallNeverRequestsOptionalWeights() async throws {
        let catalog = tinyLanguagePacks()
        let first = LocalStore(root:store.root,catalog:catalog)
        let saved = parent!
        let install = ModelInstaller(store:first) { item,_ in
            XCTAssertTrue(ModelCatalog.expected.contains(item.file))
            let url = saved.appendingPathComponent(UUID().uuidString)
            try Data("abc".utf8).write(to:url)
            return url
        }
        let result = try await install.perform(.fetch) { _ in }
        XCTAssertEqual(result.present,ModelCatalog.expected)
        let next = LocalStore(root:store.root,catalog:try catalog.selected(.tagalogEnglish))
        let supplement = ModelInstaller(store:next) { item,_ in
            XCTAssertTrue(ModelCatalog.translationFiles(.tagalogEnglish).contains(item.file))
            let url = saved.appendingPathComponent(UUID().uuidString)
            try Data("abc".utf8).write(to:url)
            return url
        }
        let ready = try await supplement.perform(.fetch) { _ in }
        XCTAssertTrue(ready.ready(for:next.catalog))
        XCTAssertEqual(try first.inspect(),result)
    }
    func testJapaneseSourceAndEnglishTargetAreSessionSpecific() throws {
        XCTAssertEqual(LocalAcoustics.joinJapanese("金 曜日 まで に B Team と 会議"),"金曜日までに B Team と会議")
        let jp = Direction.resolve(.init(text:"午後の会議です。",detected:.japanese),forced:nil,pair:.japaneseEnglish)
        XCTAssertEqual(jp.source,.japanese)
        XCTAssertFalse(jp.flags.contains(.language))
        let en = Direction.resolve(.init(text:"The next meeting",detected:.english),forced:nil,pair:.japaneseEnglish)
        XCTAssertEqual(MeetingPair.japaneseEnglish.other(en.source),.japanese)
        XCTAssertTrue(DetailCheck.check(source:"Please send this by Monday.",target:"金曜日に送ってください。").contains(.date))
        XCTAssertFalse(DetailCheck.check(source:"Monday",target:"月曜日").contains(.date))
        let mixed = Direction.resolve(.init(text:"リリースは Friday",detected:.japanese),forced:nil,pair:.japaneseEnglish)
        XCTAssertTrue(mixed.flags.contains(.mixedScripts))
        let r = routeForTest()
        let route = try CapturePlan(.separate(chinese:1,english:0),proof:proofForTest(r,lanes:[0,1]),current:r,pair:.japaneseEnglish)
        XCTAssertEqual(route.bindings,[LaneBinding(index:1,lock:.japanese),LaneBinding(index:0,lock:.english)])
        XCTAssertEqual(route.relocking(to:.english),route)
    }
    func testFilipinoRequiresExplicitLockAndCannotReuseStaleBinding() throws {
        let a = routeForTest()
        let b = routeForTest(rate:48000)
        let calibrated = proofForTest(a,lanes:[0,1])
        XCTAssertThrowsError(try CapturePlan(.single(lane:0,lock:nil),proof:calibrated,current:a,pair:.tagalogEnglish))
        XCTAssertThrowsError(try CapturePlan(.single(lane:0,lock:.japanese),proof:calibrated,current:a,pair:.tagalogEnglish))
        let plan = try CapturePlan(.single(lane:1,lock:.tagalog),proof:calibrated,current:a,pair:.tagalogEnglish)
        let opposite = plan.relocking(to:.english)
        XCTAssertEqual(plan.relocking(to:nil),plan)
        XCTAssertEqual(opposite.bindings,[LaneBinding(index:1,lock:.english)])
        XCTAssertThrowsError(try opposite.verify(b))
        XCTAssertThrowsError(try CapturePlan(.separate(chinese:0,english:1),proof:proofForTest(a,lanes:[0]),current:a,pair:.tagalogEnglish))
        let split = try CapturePlan(.separate(chinese:0,english:1),proof:calibrated,current:a,pair:.tagalogEnglish)
        XCTAssertEqual(split.bindings,[LaneBinding(index:0,lock:.tagalog),LaneBinding(index:1,lock:.english)])
        let sample = Hypothesis(text:"Huwag i-release hanggang 6:30.",detected:.tagalog,languageScore:0,event:-1)
        let tl = Direction.resolve(sample,forced:.tagalog,pair:.tagalogEnglish)
        XCTAssertEqual(tl.source,.tagalog)
        XCTAssertTrue(tl.flags.isSuperset(of:[.mixedScripts,.translation,.number]))
        XCTAssertTrue(Direction.resolve(sample,forced:.english,pair:.tagalogEnglish).flags.contains(.language))
        XCTAssertTrue(DetailCheck.check(source:"Huwag ipadala ang ulat.",target:"Send the report.").contains(.translation))
    }
    func testPunctuationAndWeekdaysForTagalogTranslationInputOnly() {
        XCTAssertEqual(TagalogText.prepare("may tanong ba kayo"),"May tanong ba kayo?")
        XCTAssertEqual(TagalogText.prepare("nasaan ang silid ng pulong"),"Nasaan ang silid ng pulong?")
        XCTAssertEqual(TagalogText.prepare("magkita tayo sa lunes ng umaga"),"Magkita tayo sa Lunes ng umaga.")
        XCTAssertEqual(TagalogText.prepare("ipadala ang ulat bago magbiyernes"),"Ipadala ang ulat bago mag Biyernes.")
        XCTAssertEqual(TagalogText.prepare("Kailangan natin ng dalawang linggo."),"Kailangan natin ng dalawang linggo.")
        XCTAssertEqual(TagalogText.prepare("Huwag i-release ang lot A12 hanggang 6:30."),"Huwag i-release ang lot A12 hanggang 6:30.")
        XCTAssertTrue(DetailCheck.check(source:"bago magbiyernes",target:"before the concert").contains(.date))
        XCTAssertFalse(DetailCheck.check(source:"bago magbiyernes",target:"before Friday").contains(.date))
    }
    func testMixedInstructionsKeepCodeNegationTimeAndNumberReviewable() {
        let raw = "I-hold muna ang lot A12. Huwag i-release hanggang 6:30. One hundred fifty cells, hindi fifteen."
        let hyp = Hypothesis(text:raw,detected:.tagalog)
        let d = Direction.resolve(hyp,forced:.tagalog,pair:.tagalogEnglish)
        XCTAssertTrue(d.flags.isSuperset(of:[.mixedScripts,.identifier,.negation,.clock,.number,.translation]))
        XCTAssertTrue(TagalogText.review("Huwag ilabas ang mga ito hanggang alas sais y medya").isSuperset(of:[.negation,.clock]))
        XCTAssertTrue(DetailCheck.check(source:"A12",target:"the batch").isSuperset(of:[.number,.translation]))
        XCTAssertTrue(DetailCheck.hasValues("labinlima"))
        XCTAssertTrue(TagalogText.review("salamat po").isEmpty)
        XCTAssertEqual(hyp.text,raw)
    }
}
