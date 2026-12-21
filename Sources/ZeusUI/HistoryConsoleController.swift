import Foundation
import ZeusBrain
import ZeusCore

@MainActor
final class HistoryConsoleController {
    struct State {
        var isOpen = false
        var sessions: [HistorySessionSummary] = []
        var query = ""
        var selectedID: String?
        var transcript: SessionTranscript?
        var replayIndex: Int?
        var movieExportMessage: String?
    }

    private(set) var state = State()
    var configuration: () -> ZeusConfig = { ZeusConfig() }
    var onStateChange: (State) -> Void = { _ in }
    private let sessionsDirectory: () -> URL
    private let moviesDirectory: () -> URL
    private let sessions: (HistoryBackendKind, String, Int) -> [HistorySessionSummary]
    private let transcript: (String) throws -> SessionTranscript
    private let reindex: (URL) throws -> Int
    private let exportMovie: (MovieExportRequest) async throws -> MovieExportResult

    init(
        sessionsDirectory: @escaping () -> URL,
        moviesDirectory: @escaping () -> URL,
        sessions: @escaping (HistoryBackendKind, String, Int) -> [HistorySessionSummary],
        transcript: @escaping (String) throws -> SessionTranscript,
        reindex: @escaping (URL) throws -> Int,
        exportMovie: @escaping (MovieExportRequest) async throws -> MovieExportResult
    ) {
        self.sessionsDirectory = sessionsDirectory
        self.moviesDirectory = moviesDirectory
        self.sessions = sessions
        self.transcript = transcript
        self.reindex = reindex
        self.exportMovie = exportMovie
    }

    // Existing AppController clients can write the published properties directly.
    func update<Value>(_ keyPath: WritableKeyPath<State, Value>, to value: Value) {
        state[keyPath: keyPath] = value
    }

    func setQuery(_ query: String) {
        guard state.query != query else { return }
        state.query = query
        if state.isOpen {
            refresh()
        } else {
            onStateChange(state)
        }
    }

    func open() {
        state.isOpen = true
        refresh()
    }

    func requestOpen(present: () -> Void) {
        open()
        present()
    }

    func close() {
        state.isOpen = false
        onStateChange(state)
    }

    func refresh() {
        state.sessions = sessions(configuration().historyBackend, state.query, 30)
        if let selectedID = state.selectedID,
           !state.sessions.contains(where: { $0.id == selectedID }) {
            state.selectedID = nil
            state.transcript = nil
            state.replayIndex = nil
        }
        if state.selectedID == nil, let first = state.sessions.first {
            loadSession(first.id)
            return
        }
        onStateChange(state)
    }

    func select(_ id: String) {
        loadSession(id)
    }

    private func loadSession(_ id: String?) {
        state.selectedID = id
        state.transcript = id.flatMap { try? transcript($0) }
        state.replayIndex = state.transcript?.steps.isEmpty == false ? 0 : nil
        onStateChange(state)
    }

    func setReplayIndex(_ index: Int?) {
        let count = state.transcript?.steps.count ?? 0
        state.replayIndex = count > 0 ? index.map { min(max($0, 0), count - 1) } : nil
        onStateChange(state)
    }

    func replayNext() {
        let count = state.transcript?.steps.count ?? 0
        state.replayIndex = HistoryConsoleModel.nextReplayIndex(
            after: state.replayIndex.map { min($0, count) }, stepCount: count
        )
        onStateChange(state)
    }

    func replayPrevious() {
        let count = state.transcript?.steps.count ?? 0
        state.replayIndex = HistoryConsoleModel.previousReplayIndex(
            before: state.replayIndex.map { max($0, 0) }, stepCount: count
        )
        onStateChange(state)
    }

    func reindexSQLiteHistory() -> Int {
        (try? reindex(sessionsDirectory())) ?? 0
    }

    func exportLatestSessionMovie() async -> URL? {
        defer { onStateChange(state) }
        guard let latest = sessions(.jsonl, "", 1).first else {
            state.movieExportMessage = "No recorded sessions to export yet."
            return nil
        }
        do {
            let transcript = try transcript(latest.id)
            let directory = moviesDirectory()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let result = try await exportMovie(MovieExportRequest(
                transcript: transcript,
                outputURL: directory.appendingPathComponent("zeus-\(latest.id).mov"),
                sessionsDirectory: sessionsDirectory()
            ))
            let liveNote = result.liveFrameCount > 0 ? ", \(result.liveFrameCount) live captures" : ""
            state.movieExportMessage = "Exported \(result.videoFrameCount) frames (\(String(format: "%.1f", result.durationSeconds))s\(liveNote)) → \(result.outputURL.path)"
            return result.outputURL
        } catch {
            state.movieExportMessage = "Movie export failed: \(error.localizedDescription)"
            return nil
        }
    }
}
