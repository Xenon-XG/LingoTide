import Foundation
import TinglanCore
do {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--pair", args.count >= 2 {
        let force = args.count >= 4 && args[2] == "--lock"
        try ReplaySuite.run(Array(args.dropFirst(force ? 4 : 2)),pairID:args[1],lock:force ? args[3] : nil)
    } else if args.first == "--prepare" {
        try await ReplaySuite.prepare(Array(args.dropFirst()))
    } else if args.first == "--timed" {
        try await ReplaySuite.timed(Array(args.dropFirst()))
    } else if args.first == "--endurance" {
        try ReplaySuite.endurance(Array(args.dropFirst()))
    } else { try ReplaySuite.run(args) }
} catch {
    FileHandle.standardError.write(Data(("Replay failed: \(error)\n").utf8))
    exit(1)
}
