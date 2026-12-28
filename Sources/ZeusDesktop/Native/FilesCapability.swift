import Foundation
import ZeusCore

/// Lists, copies, moves, renames and writes files, each looked at again afterwards.
public struct FilesCapability: NativeCapability {
    public let name = "Files"
    public let operations: [NativeCommand.Operation] = [.listFiles, .copyFiles, .moveFiles, .renameFile, .writeFile]
    public let support = "Lists, copies, moves and renames files and folders, and writes text files. What is there already is only replaced when that was asked for, and then goes to the Trash. "
        + "Not supported: deleting, hidden files, ~/Library, programs and what is inside them."
    private static let mostListed = 60
    private static let mostFiles = 200
    private static let writable: Set<String> = ["txt", "text", "md", "markdown", "csv", "tsv", "json", "html", "css", "xml", "yaml", "yml", "log", "tex", "srt", "vtt",
                                                "swift", "py", "js", "ts", "tsx", "jsx", "c", "h", "cpp", "java", "kt", "go", "rs", "rb", "php", "sql", "toml", "ini"]
    private let trash: @Sendable (URL) throws -> Void
    /// Between the change and the look at it; tests use it to spoil the result.
    private let afterwards: @Sendable () -> Void

    public init(trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }, afterwards: @escaping @Sendable () -> Void = {}) {
        (self.trash, self.afterwards) = (trash, afterwards)
    }

    public func bundleID(for operation: NativeCommand.Operation) -> String? { nil }
    /// macOS asks by itself the first time a folder like Documents is used.
    public func access(for operation: NativeCommand.Operation) -> NativeAccess { .allowed }
    public func requestAccess(for operation: NativeCommand.Operation) async -> NativeAccess { .allowed }

    // MARK: - Looking

    public func read(_ command: NativeCommand) async throws -> NativeReading {
        let folder = try FilePolicy.folder(command["folder"] ?? "")
        let query = command["query"]?.lowercased()
        let found = try Self.reporting(folder) {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey], options: .skipsHiddenFiles)
        }.filter { url in query.map(url.lastPathComponent.lowercased().contains) ?? true }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let lines = found.prefix(Self.mostListed).map { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let date = values?.contentModificationDate.map { ", " + WallTime.stamp($0, isDay: false, zone: .current) } ?? ""
            return FilePolicy.isFolder(url) ? "\(url.lastPathComponent)/" : "\(url.lastPathComponent) (\(values?.fileSize ?? 0) bytes\(date))"
        }
        return NativeReading(heading: "Files in \(folder.path)", lines: found.isEmpty ? ["none"] : lines + (found.count > lines.count ? ["… \(found.count - lines.count) more; use query"] : []))
    }

    /// "Not permitted" comes from macOS and can only be changed by the person.
    static func reporting<T>(_ url: URL, _ work: () throws -> T) throws -> T {
        do { return try work() } catch let error as CocoaError where [.fileReadNoPermission, .fileWriteNoPermission].contains(error.code) {
            throw NativeFailure.noAccess("macOS does not let Zeus use \(url.path). It can be allowed in System Settings > Privacy & Security > Files and Folders.")
        }
    }

    // MARK: - Changing

    private struct Move: Sendable { let from: URL; let to: URL; let replaces: Bool }

    public func propose(_ command: NativeCommand) async throws -> NativeProposal {
        switch command.operation {
        case .copyFiles, .moveFiles: try proposeTransfer(command)
        case .renameFile: try proposeRename(command)
        case .writeFile: try proposeText(command)
        default: throw NativeFailure.refused("This only looks something up.")
        }
    }

    private func proposeTransfer(_ command: NativeCommand) throws -> NativeProposal {
        let folder = try FilePolicy.folder(command["to"] ?? ""), files = try command.list("files").map(FilePolicy.existing)
        guard !files.isEmpty, files.count <= Self.mostFiles else { throw NativeFailure.refused("Name between 1 and \(Self.mostFiles) files.") }
        let isCopy = command.operation == .copyFiles
        let moves = try files.map { file in
            guard !(folder.path + "/").hasPrefix(file.path + "/") else { throw NativeFailure.refused("\(file.path) cannot go into itself.") }
            return try target(from: file, to: folder.appendingPathComponent(file.lastPathComponent), command)
        }
        guard Set(moves.map { $0.to.path.lowercased() }).count == moves.count else { throw NativeFailure.refused("Several of the files have the same name, so they cannot be in one folder. Nothing was changed.") }
        let names = moves.map { "\($0.from.lastPathComponent)\($0.replaces ? " (replaces the one there, which goes to the Trash)" : "")" }.joined(separator: ", ")
        return proposal(command, moves, isCopy: isCopy, preview: "\(isCopy ? "Copy" : "Move") \(moves.count == 1 ? "" : "\(moves.count) files: ")\(names) from \(Set(files.map { $0.deletingLastPathComponent().path }).sorted().joined(separator: ", ")) to \(folder.path)", destination: folder.path)
    }

    private func proposeRename(_ command: NativeCommand) throws -> NativeProposal {
        let file = try FilePolicy.existing(command["file"] ?? ""), name = (command["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 255, !name.contains(#/[\/:\n]/#), !name.hasPrefix(".") else { throw NativeFailure.refused("\"\(name)\" cannot be the name of a file.") }
        let ending = file.pathExtension
        if !ending.isEmpty, !FilePolicy.isFolder(file), (name as NSString).pathExtension.lowercased() != ending.lowercased() {
            throw NativeFailure.refused("The new name must keep the ending .\(ending), as another ending does not change what is in the file.")
        }
        let move = try target(from: file, to: file.deletingLastPathComponent().appendingPathComponent(name), command)
        return proposal(command, [move], isCopy: false, preview: "Rename \(file.path) to \(name)", destination: file.deletingLastPathComponent().path)
    }

    private func target(from: URL, to: URL, _ command: NativeCommand) throws -> Move {
        _ = try FilePolicy.url(to.path)
        guard from.path != to.path else { throw NativeFailure.refused("\(from.lastPathComponent) already is in \(to.deletingLastPathComponent().path) with this name.") }
        // "Report.txt" to "report.txt" is the same file on most Macs.
        let isSameFile = from.path.lowercased() == to.path.lowercased()
        guard FileManager.default.fileExists(atPath: to.path), !isSameFile else { return Move(from: from, to: to, replaces: false) }
        guard command.isOn("replace") else {
            throw NativeFailure.refused("There already is a \(to.lastPathComponent) in \(to.deletingLastPathComponent().path). Nothing was changed. Free: \(FilePolicy.freeName(for: to)). Add replace: yes only if the person asked to replace it.")
        }
        guard !FilePolicy.isFolder(to), !FilePolicy.isFolder(from), !FilePolicy.isPackage(to), !FilePolicy.isPackage(from) else {
            throw NativeFailure.refused("A whole folder or app package is not replaced. Nothing was changed.")
        }
        return Move(from: from, to: to, replaces: true)
    }

    private func proposal(_ command: NativeCommand, _ moves: [Move], isCopy: Bool, preview: String, destination: String) -> NativeProposal {
        let trash = trash, afterwards = afterwards, before = moves.map { Fingerprint($0.from) }
        return NativeProposal(command: command, preview: preview, effect: moves.contains(where: \.replaces) ? .replaces : .ordinary, destination: destination, apply: {
            var done: [Move] = []
            do {
                for (move, known) in zip(moves, before) {
                    try Task.checkCancellation()
                    guard Fingerprint(move.from) == known else { throw NativeFailure.refused("\(move.from.lastPathComponent) was changed meanwhile.") }
                    if !move.replaces, move.from.path.lowercased() != move.to.path.lowercased(), FileManager.default.fileExists(atPath: move.to.path) {
                        throw NativeFailure.refused("Meanwhile there is a \(move.to.lastPathComponent) in \(destination).")
                    }
                    try Self.carryOut(move, isCopy: isCopy, trash: trash)
                    done.append(move)
                }
            } catch {
                // All or nothing: what was done before the problem is taken back.
                var left: [String] = []
                for move in done.reversed() where !move.replaces {
                    do { try isCopy ? FileManager.default.removeItem(at: move.to) : FileManager.default.moveItem(at: move.to, to: move.from) } catch { left.append(move.to.path) }
                }
                left += done.filter(\.replaces).map(\.to.path)
                let reason = (error as? NativeFailure)?.localizedDescription ?? (error is CancellationError ? "It was stopped." : "It did not work: \(error.localizedDescription)")
                if case .uncertain? = error as? NativeFailure, left.isEmpty { throw error }
                throw left.isEmpty ? NativeFailure.refused("\(reason) Nothing was changed.") : NativeFailure.uncertain("\(reason) These were already changed: \(left.joined(separator: ", ")).")
            }
            afterwards()
            return destination
        }, check: { _ in
            var problems: [String] = []
            for (move, known) in zip(moves, before) {
                if Fingerprint(move.to) != known { problems.append("\(move.to.path) is \(FileManager.default.fileExists(atPath: move.to.path) ? "not the same as the original" : "missing").") }
                if isCopy, Fingerprint(move.from) != known { problems.append("The original \(move.from.path) is not as it was.") }
                if !isCopy, move.from.path.lowercased() != move.to.path.lowercased(), FileManager.default.fileExists(atPath: move.from.path) { problems.append("\(move.from.path) is still there.") }
            }
            return NativeCheck(observed: moves.map(\.to.path).joined(separator: ", "), problems: problems, files: moves.map(\.to.path))
        })
    }

    /// The new file is complete before it gets its name, and what it replaces is only then taken away.
    private static func carryOut(_ move: Move, isCopy: Bool, trash: (URL) throws -> Void) throws {
        let files = FileManager.default
        try reporting(move.to) {
            guard isCopy || move.replaces else { return try files.moveItem(at: move.from, to: move.to) }
            let waiting = move.to.deletingLastPathComponent().appendingPathComponent(".zeus-\(UUID().uuidString)")
            defer { try? files.removeItem(at: waiting) }
            try files.copyItem(at: move.from, to: waiting)
            guard Fingerprint(waiting) == Fingerprint(move.from) else { throw NativeFailure.refused("The copy was not the same as the original.") }
            if move.replaces { try trash(move.to) }
            do { try files.moveItem(at: waiting, to: move.to) } catch {
                throw move.replaces ? NativeFailure.uncertain("\(move.to.lastPathComponent) is in the Trash, but the new one could not be put in its place: \(error.localizedDescription)") : error
            }
            if !isCopy {
                do { try trash(move.from) } catch { throw NativeFailure.uncertain("\(move.to.path) is in its place, but \(move.from.path) is still there too: \(error.localizedDescription)") }
            }
        }
    }

    private func proposeText(_ command: NativeCommand) throws -> NativeProposal {
        let file = try FilePolicy.url(command["file"] ?? ""), text = command["text"] ?? ""
        _ = try FilePolicy.folder(file.deletingLastPathComponent().path)
        guard Self.writable.contains(file.pathExtension.lowercased()) else {
            throw NativeFailure.refused("Zeus writes only text files this way, not \(file.pathExtension.isEmpty ? "files without an ending" : ".\(file.pathExtension)"). Use edit_document for Word, Excel and PowerPoint files that are there.")
        }
        let isThere = FileManager.default.fileExists(atPath: file.path)
        if isThere, !command.isOn("replace") {
            throw NativeFailure.refused("\(file.path) is there already. Nothing was changed. Free: \(FilePolicy.freeName(for: file)). Add replace: yes only if the person asked to replace it.")
        }
        guard !isThere || !FilePolicy.isFolder(file) else { throw NativeFailure.refused("\(file.path) is a folder.") }
        let data = Data(text.utf8), trash = trash, afterwards = afterwards, known = Fingerprint(file)
        return NativeProposal(command: command, preview: "Write \(data.count) bytes of text to \(file.path)\(isThere ? ", replacing the file there, which goes to the Trash" : "")",
                              effect: isThere ? .replaces : .ordinary, destination: file.path, key: "\(file.path)\n\(text)", apply: {
            guard Fingerprint(file) == known else { throw NativeFailure.refused("\(file.lastPathComponent) was changed meanwhile. Nothing was changed.") }
            try Self.reporting(file) {
                let waiting = file.deletingLastPathComponent().appendingPathComponent(".zeus-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: waiting) }
                try data.write(to: waiting)
                if isThere { try trash(file) }
                do { try FileManager.default.moveItem(at: waiting, to: file) } catch {
                    throw isThere ? NativeFailure.uncertain("The old \(file.lastPathComponent) is in the Trash, but the new one could not be put in its place: \(error.localizedDescription)") : error
                }
            }
            afterwards()
            return file.path
        }, check: { _ in
            let isRight = (try? Data(contentsOf: file)) == data
            return NativeCheck(observed: file.path, problems: isRight ? [] : ["\(file.path) does not hold the text."], files: [file.path])
        })
    }
}
