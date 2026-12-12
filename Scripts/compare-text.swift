import Foundation
@testable import TinglanCore

// Optional host-only reference-text comparison. No audio or network code.
// Compile against the unmodified SwiftPM debug module of this revision.
let a = CommandLine.arguments
guard a.count == 5, let pair = MeetingPair(rawValue:a[1]) else { throw LocalFailure.notPrepared }
let folder = URL(fileURLWithPath:a[2],isDirectory:true)
let model = try LocalInterpreter(at:folder,pair:pair)
let requests = try JSONDecoder().decode([[String]].self,from:Data(contentsOf:URL(fileURLWithPath:a[3])))
var outputs = [[String]]()
for fields in requests {
    guard fields.count == 2,let from = pair.languages.first(where: { $0.tag == fields[0] }) else {
        throw LocalFailure.notPrepared
    }
    do {
        let translated = try model.translate(fields[1],from:from,beam:2)
        outputs.append([translated.text,translated.flags.contains(.incomplete) ? "truncated" : "ok"])
    } catch { outputs.append(["","failed"]) }
}
try JSONEncoder().encode(outputs).write(to:URL(fileURLWithPath:a[4]),options:.atomic)
