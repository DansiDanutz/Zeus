import Foundation
import Testing
import ZeusCore
@testable import ZeusBrain
@testable import ZeusUI

@MainActor
struct HistoryConsoleControllerTests {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var sessions: URL { root.appendingPathComponent("sessions") }
        var movies: URL { root.appendingPathComponent("movies") }
        var database: URL { root.appendingPathComponent("history.sqlite3") }

        func save(_ id: String, goal: String, steps: Int = 0) throws {
            let transcript = SessionTranscript(
                sessionID: id, goal: goal, provider: .openai, model: "fixture",
                interactionMode: .act, reviewMode: .safe,
                steps: (0..<steps).map {
                    TranscriptStep(step: $0, actionSummary: "Click", risk: "low", verdict: "executed")
                }
            )
            try transcript.save(to: sessions)
        }

        @MainActor
        func controller(
            sessions query: ((HistoryBackendKind, String, Int) -> [HistorySessionSummary])? = nil,
            export: @escaping (MovieExportRequest) async throws -> MovieExportResult = {
                _ in throw MovieExportError.noFrames
            }
        ) -> HistoryConsoleController {
            let store = HistoryStore(directory: sessions)
            let model = HistoryConsoleModel(store: store)
            return HistoryConsoleController(
                sessionsDirectory: { sessions },
                moviesDirectory: { movies },
                sessions: query ?? { _, query, limit in model.sessions(query: query, limit: limit) },
                transcript: store.transcript(sessionID:),
                reindex: { directory in
                    try HistoryIndex(
                        transcriptDirectory: directory, backend: .sqlite, sqliteURL: database
                    ).reindex(force: true)
                },
                exportMovie: export
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func searchSelectionReplayAndClose() throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.save("flight", goal: "Book a flight", steps: 2)
        try fixture.save("crop", goal: "Crop a screenshot")
        let model = HistoryConsoleModel(store: HistoryStore(directory: fixture.sessions))
        var queriedBackend: HistoryBackendKind?
        let controller = fixture.controller(sessions: { backend, query, limit in
            queriedBackend = backend
            return model.sessions(query: query, limit: limit)
        })
        controller.configuration = { ZeusConfig(historyBackend: .sqlite) }
        var observed = HistoryConsoleController.State()
        controller.onStateChange = { observed = $0 }

        controller.open()
        #expect(observed.isOpen)
        #expect(observed.sessions.count == 2)
        #expect(queriedBackend == .sqlite)
        controller.setQuery("crop")
        #expect(observed.sessions.map(\.id) == ["crop"])
        #expect(observed.selectedID == "crop")
        #expect(observed.transcript?.sessionID == "crop")
        controller.setReplayIndex(3)
        #expect(observed.replayIndex == nil)

        controller.setQuery("")
        controller.select("flight")
        #expect(observed.transcript?.sessionID == "flight")
        #expect(observed.replayIndex == 0)
        controller.setReplayIndex(Int.max)
        #expect(observed.replayIndex == 1)
        controller.replayNext()
        #expect(observed.replayIndex == 1)
        controller.replayPrevious()
        #expect(observed.replayIndex == 0)
        controller.setReplayIndex(Int.min)
        #expect(observed.replayIndex == 0)
        controller.setReplayIndex(nil)
        #expect(observed.replayIndex == nil)
        controller.refresh()
        #expect(observed.selectedID == "flight")

        controller.setQuery("flight")
        controller.close()
        #expect(!observed.isOpen)
        #expect(observed.query == "flight")
        #expect(observed.sessions.map(\.id) == ["flight"])
        #expect(observed.selectedID == "flight")
        #expect(observed.transcript?.sessionID == "flight")
        #expect(observed.replayIndex == nil)
    }

    @Test func refreshAndClosePreserveStandalonePreviewTranscript() throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let controller = fixture.controller()
        var observed = HistoryConsoleController.State()
        controller.onStateChange = { observed = $0 }
        let preview = SessionTranscript(
            sessionID: "preview", goal: "Preview", provider: .demo, model: "fixture",
            interactionMode: .act, reviewMode: .safe,
            steps: [
                TranscriptStep(step: 1, actionSummary: "One", risk: "low", verdict: "executed"),
                TranscriptStep(step: 2, actionSummary: "Two", risk: "low", verdict: "executed"),
            ]
        )

        controller.update(\.transcript, to: preview)
        controller.setReplayIndex(0)
        controller.refresh()
        controller.close()

        #expect(!observed.isOpen)
        #expect(observed.selectedID == nil)
        #expect(observed.sessions.isEmpty)
        #expect(observed.transcript == preview)
        #expect(observed.replayIndex == 0)

        controller.replayNext()
        #expect(observed.replayIndex == 1)
        controller.replayPrevious()
        #expect(observed.replayIndex == 0)
    }

    @Test func reindexUsesInjectedSessionsDirectory() throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.save("indexed", goal: "Index this transcript")
        let controller = fixture.controller()
        #expect(controller.reindexSQLiteHistory() == 1)
        let store = try SQLiteHistoryStore(url: fixture.database)
        #expect(store.recent().map(\.id) == ["indexed"])
    }

    @Test func exportReportsEmptyHistoryFailureAndSuccess() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let controller = fixture.controller()
        #expect(await controller.exportLatestSessionMovie() == nil)
        #expect(controller.state.movieExportMessage == "No recorded sessions to export yet.")
        try fixture.save("latest", goal: "Export this session")
        #expect(await controller.exportLatestSessionMovie() == nil)
        #expect(controller.state.movieExportMessage == "Movie export failed: No frames were generated for the movie.")

        let successful = fixture.controller(export: { request in
            #expect(request.transcript.sessionID == "latest")
            #expect(request.sessionsDirectory == fixture.sessions)
            #expect(request.outputURL == fixture.movies.appendingPathComponent("zeus-latest.mov"))
            return MovieExportResult(
                outputURL: request.outputURL, durationSeconds: 2.5, videoFrameCount: 60,
                liveFrameCount: 1, width: 1280, height: 720, hasAudioTrack: false,
                embeddedInstructions: ""
            )
        })
        let output = await successful.exportLatestSessionMovie()
        #expect(output?.lastPathComponent == "zeus-latest.mov")
        #expect(successful.state.movieExportMessage?.hasPrefix("Exported 60 frames (2.5s, 1 live captures)") == true)
    }
}
