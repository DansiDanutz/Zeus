import Foundation
import Testing
@testable import ZeusCore
@testable import ZeusDesktop

/// Files in a folder made for the test, with a Trash of its own.
struct FilesCapabilityTests {
    private func change(_ folder: TestFolder, _ operation: String, _ fields: [String: String], afterwards: @escaping @Sendable () -> Void = {}) async throws -> (command: NativeCommand, check: NativeCheck) {
        let proposal = try await FilesCapability(trash: folder.trash, afterwards: afterwards).propose(NativeCommand(operation: operation, fields: fields))
        return (proposal.command, try await proposal.check(try await proposal.apply()))
    }

    @Test func `files are listed without hidden ones`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        try ["a.txt", ".secret", "Sub/b.txt", "note 10.md", "note 9.md"].forEach { try folder.write($0) }
        let reading = try await FilesCapability().read(NativeCommand(operation: "list_files", fields: ["folder": folder.url.path]))
        #expect(reading.lines.map { $0.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces) } == ["a.txt", "note 9.md", "note 10.md", "Sub/", "Trash/"])
    }

    @Test func `several files are copied and moved, whole folders too`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let files = try [folder.write("a.txt", "A"), folder.write("Sub/b.txt", "B")]
        try folder.write("Target/keep.txt")
        let copied = try await change(folder, "copy_files", ["files": files.joined(separator: "\n"), "to": folder.path("Target")])
        #expect(copied.check.problems.isEmpty && copied.command.summary.hasPrefix("Copy 2 files: a.txt, b.txt") && copied.command.effect == .ordinary)
        #expect(folder.names("Target") == ["a.txt", "b.txt", "keep.txt"] && folder.text("a.txt") == "A")
        let moved = try await change(folder, "move_files", ["files": folder.path("Sub"), "to": folder.path("Target")])
        #expect(moved.check.problems.isEmpty && folder.text("Target/Sub/b.txt") == "B" && folder.names() == ["Target", "a.txt"])
    }

    @Test func `a taken name stops everything, and replacing has to be asked for`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let files = try [folder.write("new.txt", "N"), folder.write("a.txt", "A")].joined(separator: "\n")
        try folder.write("Target/a.txt", "old")
        await #expect { try await change(folder, "copy_files", ["files": files, "to": folder.path("Target")]) } throws: { $0.localizedDescription.contains("Free: a 2.txt") }
        #expect(folder.names("Target") == ["a.txt"] && folder.text("Target/a.txt") == "old")
        let done = try await change(folder, "copy_files", ["files": files, "to": folder.path("Target"), "replace": "yes"])
        #expect(done.command.effect == .replaces && done.check.problems.isEmpty && folder.text("Target/a.txt") == "A" && folder.text("Trash/a.txt") == "old")
    }

    @Test func `when one of several cannot be done the others are taken back`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let files = try [folder.write("a.txt", "A"), folder.write("b.txt", "B")].joined(separator: "\n")
        try folder.write("Target/x.txt")
        let proposal = try await FilesCapability(trash: folder.trash).propose(NativeCommand(operation: "move_files", fields: ["files": files, "to": folder.path("Target")]))
        try folder.write("Target/b.txt", "someone else")
        await #expect { try await proposal.apply() } throws: { $0.localizedDescription.hasSuffix("Nothing was changed.") }
        #expect(folder.text("a.txt") == "A" && folder.text("b.txt") == "B" && folder.names("Target") == ["b.txt", "x.txt"] && folder.text("Target/b.txt") == "someone else")
    }

    @Test func `a file is renamed with its ending, also when only capital letters change`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = try folder.write("Report.txt", "R")
        #expect(try await change(folder, "rename_file", ["file": file, "name": "report.txt"]).check.problems.isEmpty)
        #expect(folder.names() == ["report.txt"])
        for name in ["report.pdf", "a/b.txt", ".report.txt", ""] {
            await #expect(throws: (any Error).self) { try await change(folder, "rename_file", ["file": folder.path("report.txt"), "name": name]) }
        }
        #expect(folder.names() == ["report.txt"])
    }

    @Test func `a text is written, and what was there goes to the Trash only when asked`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = folder.path("notes.md")
        #expect(try await change(folder, "write_file", ["file": file, "text": "Știri\n"]).check.problems.isEmpty)
        await #expect(throws: NativeFailure.self) { try await change(folder, "write_file", ["file": file, "text": "x"]) }
        #expect(folder.text("notes.md") == "Știri\n")
        #expect(try await change(folder, "write_file", ["file": file, "text": "x", "replace": "yes"]).command.effect == .replaces)
        #expect(folder.text("notes.md") == "x" && folder.text("Trash/notes.md") == "Știri\n")
        for name in ["run.command", "a.docx", "plain", "launch.plist"] { await #expect(throws: NativeFailure.self) { try await change(folder, "write_file", ["file": folder.path(name), "text": "x"]) } }
    }

    @Test func `a copy that was spoiled is noticed`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = try folder.write("a.txt", "A"), target = folder.path("Target/a.txt")
        try folder.write("Target/x.txt")
        let done = try await change(folder, "copy_files", ["files": file, "to": folder.path("Target")]) { try? "other".write(toFile: target, atomically: true, encoding: .utf8) }
        #expect(done.check.problems == ["\(target) is not the same as the original."])
    }

    @Test(arguments: ["~/.ssh/config", "~/Library/Preferences/a.plist", "/etc/hosts", "/Applications/Mail.app/Contents/Info.plist", "/System/x.txt", "notes.txt", "~/Pictures/Photos Library.photoslibrary/a.jpg", "~/Documents/../.zshrc"])
    func `settings, keys and programs are out of reach`(path: String) { #expect(throws: NativeFailure.self) { try FilePolicy.url(path) } }

    @Test(arguments: ["~/Documents/a.txt", "~/Desktop/My folder/a.txt", "/Volumes/Backup/a.txt", "~/Library/Mobile Documents/com~apple~CloudDocs/a.txt"])
    func `the person's own folders are not`(path: String) throws { _ = try FilePolicy.url(path) }

    @Test func `a link does not lead out of the allowed folders`() throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        try FileManager.default.createSymbolicLink(atPath: folder.path("link"), withDestinationPath: "/etc")
        #expect(throws: NativeFailure.self) { try FilePolicy.url(folder.path("link/hosts")) }
        #expect(throws: NativeFailure.self) { try FilePolicy.url(folder.path("link")) }
    }

    @Test(arguments: ["Demo.app", "Photos.photoslibrary"])
    func `app bundles and libraries cannot be moved, copied, renamed, or replaced`(packageName: String) async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let src = try folder.write("src/\(packageName)/Contents/Info.plist", "a")
        let srcPkg = URL(fileURLWithPath: src).deletingLastPathComponent().deletingLastPathComponent().path
        let dst = try folder.write("dst/\(packageName)/Contents/Info.plist", "b")
        _ = dst
        let dstFolder = folder.path("dst")
        await #expect(throws: NativeFailure.self) { try await change(folder, "move_files", ["files": srcPkg, "to": dstFolder]) }
        await #expect(throws: NativeFailure.self) { try await change(folder, "move_files", ["files": srcPkg, "to": dstFolder, "replace": "yes"]) }
        await #expect(throws: NativeFailure.self) { try await change(folder, "copy_files", ["files": srcPkg, "to": dstFolder, "replace": "yes"]) }
        await #expect(throws: NativeFailure.self) { try await change(folder, "rename_file", ["file": srcPkg, "name": "Renamed.\((packageName as NSString).pathExtension)"]) }
        #expect(folder.text("src/\(packageName)/Contents/Info.plist") == "a")
        #expect(folder.text("dst/\(packageName)/Contents/Info.plist") == "b")
    }
}
