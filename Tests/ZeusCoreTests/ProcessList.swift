import Foundation

enum ProcessList {
    static func contains(_ text: String) -> Bool {
        let ps = Process(), out = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "args="]
        ps.standardOutput = out
        guard (try? ps.run()) != nil else { return true }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return String(decoding: data, as: UTF8.self).contains(text)
    }

    static func waitUntilGone(_ text: String) async -> Bool {
        for _ in 0..<50 {
            if !contains(text) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}
