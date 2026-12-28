import Foundation
import ZeusDesktop

/// `zeus mac`: what Zeus can do without a window, as seen from this program. The permissions belong to the program that asks,
/// so the Zeus app can have more of them than the Terminal.
enum NativeCommandLine {
    static func run(args: [String]) -> Int32 {
        guard args.isEmpty || args == ["status"] else {
            fputs("Usage: zeus mac [status]\n", stderr)
            return 2
        }
        for row in NativeDesk.standard.status() { print("\(row.name): \(row.state)\n  \(row.support)") }
        return 0
    }
}
