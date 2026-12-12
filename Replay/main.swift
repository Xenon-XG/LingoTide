import Foundation
import TinglanCore
do {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--history-audit" {
        try await ReplaySuite.verifyHistory(Array(args.dropFirst()))
    } else if args.first == "--pair", args.count >= 2 {
        let force = args.count >= 4 && args[2] == "--lock"
        let remaining = Array(args.dropFirst(force ? 4 : 2))
        if remaining.first == "--timed" {
            try await ReplaySuite.timed(Array(remaining.dropFirst()),pairID:args[1],lock:force ? args[3] : nil)
        } else { try ReplaySuite.run(remaining,pairID:args[1],lock:force ? args[3] : nil) }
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
