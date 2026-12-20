import Foundation
import Testing
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusVoice

// MARK: - Mock Parakeet worker harness

/// Tiny inline `/usr/bin/python3` worker speaking the real binary protocol (no MLX model needed).
private struct MockWorker {
    enum Mode: String {
        case echo
        case hang
        case exitImmediately
    }

    let directory: URL
    let scriptURL: URL
    let logURL: URL

    init(mode: Mode, readyDelaySeconds: Double) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-parakeet-mock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directory = dir
        scriptURL = dir.appendingPathComponent("worker.py")
        logURL = dir.appendingPathComponent("frames.log")
        let script = """
        import json, struct, sys, time
        LOG = \(MockWorker.pythonLiteral(logURL.path))
        MODE = "\(mode.rawValue)"
        if MODE == "exitImmediately":
            sys.exit(3)
        time.sleep(\(readyDelaySeconds))
        sys.stdout.write('{"ready": true}\\n'); sys.stdout.flush()

        def read_exact(n):
            buf = b""
            while len(buf) < n:
                chunk = sys.stdin.buffer.read(n - len(buf))
                if not chunk:
                    return None
                buf += chunk
            return buf

        while True:
            header = read_exact(8)
            if header is None:
                break
            rid, count = struct.unpack("<II", header)
            read_exact(count * 4)
            with open(LOG, "a") as f:
                f.write("%d %d\\n" % (rid, count))
            if MODE == "hang":
                time.sleep(120)
            else:
                sys.stdout.write(json.dumps({"id": rid, "text": "mock transcript"}) + "\\n")
                sys.stdout.flush()
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
    }

    func makeTranscriber(launchAttemptsLimit: Int = 3) -> ParakeetTranscriber {
        let status = ParakeetStatus(
            pythonPath: "/usr/bin/python3",
            workerScriptPath: scriptURL.path,
            modelSnapshotPath: directory.path
        )
        return ParakeetTranscriber(statusProvider: { status }, launchAttemptsLimit: launchAttemptsLimit)
    }

    func loggedFrames() -> [String] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func pythonLiteral(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

private func waitFor(timeout: Double = 3.0, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

private let oneSecondOfSilence = [Float](repeating: 0, count: Int(ParakeetTranscriber.sampleRate))

@Suite("VoiceAndSafetyV25", .serialized)
struct VoiceAndSafetyV25Tests {
    // MARK: - Parakeet readiness

    @Test("waitUntilReady returns true when the worker reports ready before the timeout")
    func readyWaiterResolvesTrue() async throws {
        let worker = try MockWorker(mode: .echo, readyDelaySeconds: 0.15)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber()

        let ready = await transcriber.warmUp(timeoutSeconds: 10)

        #expect(ready)
        #expect(await transcriber.waitUntilReady(timeoutSeconds: 0.1))
        await transcriber.shutdown()
    }

    @Test("waitUntilReady returns false on timeout while the worker is still loading")
    func readyWaiterTimesOut() async throws {
        let worker = try MockWorker(mode: .echo, readyDelaySeconds: 30)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber()

        let started = Date()
        let ready = await transcriber.warmUp(timeoutSeconds: 0.2)

        #expect(!ready)
        #expect(Date().timeIntervalSince(started) < 12)
        await transcriber.shutdown()
    }

    @Test("waitUntilReady returns false when the worker process exits before ready")
    func readyWaiterResolvesFalseOnExit() async throws {
        let worker = try MockWorker(mode: .exitImmediately, readyDelaySeconds: 0)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber()

        let started = Date()
        let ready = await transcriber.warmUp(timeoutSeconds: 10)

        #expect(!ready)
        #expect(Date().timeIntervalSince(started) < 12)
        await transcriber.shutdown()
    }

    @Test("waitUntilReady returns false immediately when nothing is installed")
    func readyWaiterWithoutInstall() async {
        let missing = ParakeetStatus(pythonPath: nil, workerScriptPath: nil, modelSnapshotPath: nil)
        let transcriber = ParakeetTranscriber(statusProvider: { missing }, launchAttemptsLimit: 3)

        #expect(await transcriber.warmUp(timeoutSeconds: 5) == false)
        #expect(await transcriber.hasWorkerProcess == false)
        let text = await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 0.1, requestTimeoutSeconds: 0.5)
        #expect(text == nil)
    }

    @Test("shutdown resolves pending ready waiters with false")
    func shutdownResolvesWaiters() async throws {
        let worker = try MockWorker(mode: .echo, readyDelaySeconds: 30)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber()
        async let ready = transcriber.warmUp(timeoutSeconds: 30)
        try await Task.sleep(for: .milliseconds(150))

        await transcriber.shutdown()

        #expect(await ready == false)
    }

    @Test("transcribe waits for readiness instead of silently returning nil")
    func transcribeWaitsForReady() async throws {
        let worker = try MockWorker(mode: .echo, readyDelaySeconds: 0.3)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber()

        let text = await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 10, requestTimeoutSeconds: 5)

        #expect(text == "mock transcript")
        await transcriber.shutdown()
    }

    @Test("transcribe returns nil (Whisper fallback) when readiness exceeds the ready wait")
    func transcribeFallsBackWhenNotReady() async throws {
        let worker = try MockWorker(mode: .echo, readyDelaySeconds: 30)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber()

        let text = await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 0.2, requestTimeoutSeconds: 5)

        #expect(text == nil)
        await transcriber.shutdown()
    }

    // MARK: - Deferred GPU pre-wake

    @Test("prewakeGPU before ready is deferred and sends the 1 s silence frame once ready arrives")
    func deferredPrewake() async throws {
        let worker = try MockWorker(mode: .echo, readyDelaySeconds: 0.4)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber()

        await transcriber.prewakeGPU()
        #expect(await transcriber.hasWorkerProcess)
        #expect(await transcriber.isWorkerReady == false)
        #expect(worker.loggedFrames().isEmpty)

        let arrived = await waitFor(timeout: 8) { !worker.loggedFrames().isEmpty }

        #expect(arrived)
        #expect(await transcriber.isWorkerReady)
        let frame = worker.loggedFrames().first?.split(separator: " ").map(String.init)
        #expect(frame?.count == 2)
        #expect(frame?.last == "\(Int(ParakeetTranscriber.sampleRate))")
        await transcriber.shutdown()
    }

    // MARK: - Per-request timeout

    @Test("a hung worker request times out with nil, tears the worker down and allows a recovery launch")
    func requestTimeoutTearsDownWorker() async throws {
        let worker = try MockWorker(mode: .hang, readyDelaySeconds: 0)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber(launchAttemptsLimit: 1)

        let started = Date()
        let text = await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 10, requestTimeoutSeconds: 0.4)
        let elapsed = Date().timeIntervalSince(started)

        #expect(text == nil)
        #expect(elapsed < 8)
        #expect(await transcriber.hasWorkerProcess == false)
        #expect(await transcriber.isWorkerReady == false)
        // Even with a launch limit of 1, one recovery launch is granted after a wedge.
        #expect(await transcriber.warmUp(timeoutSeconds: 10))
        await transcriber.shutdown()
    }

    @Test("concurrent requests against a wedged worker each resume exactly once")
    func concurrentTimeoutsResumeOnce() async throws {
        let worker = try MockWorker(mode: .hang, readyDelaySeconds: 0)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber()
        #expect(await transcriber.warmUp(timeoutSeconds: 10))

        async let first = transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 5, requestTimeoutSeconds: 0.3)
        async let second = transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 5, requestTimeoutSeconds: 0.6)
        let results = await [first, second]

        #expect(results == [nil, nil])
        await transcriber.shutdown()
    }

    @Test("a healthy worker answers within the request timeout and stays alive")
    func healthyRequest() async throws {
        let worker = try MockWorker(mode: .echo, readyDelaySeconds: 0)
        defer { worker.cleanup() }
        let transcriber = worker.makeTranscriber()

        let first = await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 10, requestTimeoutSeconds: 5)
        let second = await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 10, requestTimeoutSeconds: 5)

        #expect(first == "mock transcript")
        #expect(second == "mock transcript")
        #expect(await transcriber.hasWorkerProcess)
        await transcriber.shutdown()
    }

    @Test("worker lookup never falls back to a hardcoded ~/Zeus checkout")
    func noHardcodedHomeZeusWorker() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let status = ParakeetTranscriber.inspectStatus(environment: [:])
        #expect(status.workerScriptPath != "\(home)/Zeus/scripts/zeus_parakeet_worker.py")
    }

    // MARK: - Spotify router / SafetyGate harmony

    private let ctx = WindowContextSnapshot()

    private func risk(_ url: String) -> RiskLevel {
        SafetyGate.classifyRisk(action: .openURL(url: url), context: ctx)
    }

    @Test("router-emitted Spotify URIs classify as elevated, matching http(s)")
    func routerSpotifyIsElevated() {
        let home = DirectSiteRouter.match("open spotify")
        let search = DirectSiteRouter.match("search spotify for jazz")
        #expect(home == .openURL(url: "spotify:home"))
        #expect(search == .openURL(url: "spotify:search:jazz"))
        #expect(risk("spotify:home") == .elevated)
        #expect(risk("spotify:search:jazz") == .elevated)
        #expect(risk("https://github.com/") == .elevated)
    }

    @Test("router percent-encodes unsafe, control and non-ASCII characters in Spotify queries")
    func routerEncodesSpotifyQueries() throws {
        let messy = try #require(DirectSiteRouter.buildURL(site: "spotify", query: "bad\nline & más;rm -rf /"))
        #expect(messy.absoluteString.hasPrefix("spotify:search:"))
        #expect(!messy.absoluteString.contains("\n"))
        #expect(!messy.absoluteString.contains("%0A"))
        #expect(!messy.absoluteString.contains(";"))
        #expect(!messy.absoluteString.contains("/"))
        #expect(risk(messy.absoluteString) == .elevated)

        let spaced = try #require(DirectSiteRouter.buildURL(site: "spotify", query: "lo-fi beats"))
        #expect(spaced.absoluteString == "spotify:search:lo-fi%20beats")
        #expect(risk(spaced.absoluteString) == .elevated)
    }

    @Test("other custom schemes and malformed Spotify URIs stay destructive",
          arguments: [
              "spotify:other:foo",
              "spotify:eval:rm",
              "spotify:search:bad\nline",
              "spotify:search:bad line",
              "spotify:search:a;b",
              "spotify:search:http://evil.example",
              "spotify:search:",
              "spotify:search:%0A",
              "spotify:search:%ZZ",
              "spotify:search:%4",
              "spotify:home/extra",
              "file:///etc/passwd",
              "javascript:alert(1)",
              "ssh://host",
              "tel:911",
          ])
    func unsafeSchemesStayDestructive(raw: String) {
        #expect(risk(raw) == .destructive)
    }

    // MARK: - Localized destructive labels

    private func clickRisk(_ label: String) -> RiskLevel {
        SafetyGate.classifyRisk(
            action: .click(target: .query(label), button: .left, clicks: 1),
            context: ctx
        )
    }

    @Test("localized destructive UI labels classify as destructive",
          arguments: [
              "Eliminar archivo", "Vaciar papelera", "Comprar ahora", "Confirmar pago", "Enviar dinero", "Realizar pedido",
              "Supprimer", "Vider la corbeille", "Acheter", "Confirmer le paiement", "Passer la commande", "Envoyer de l'argent",
              "Löschen", "Papierkorb leeren", "Jetzt kaufen", "Zahlung bestätigen", "Bestellung aufgeben", "Geld senden",
              "Șterge", "Sterge fișierul", "Golește coșul", "Cumpără acum", "Confirmă plata", "Trimite bani", "Plasează comanda",
          ])
    func localizedDestructiveLabels(label: String) {
        #expect(clickRisk(label) == .destructive)
    }

    @Test("repeated hangs after a healthy reply stop relaunching past maxRecoverableTimeouts")
    func repeatedTimeoutsStopRelaunching() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-parakeet-hang-cap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let scriptURL = dir.appendingPathComponent("worker.py")
        let countURL = dir.appendingPathComponent("launches.txt")
        let script = """
        import json, struct, sys, time
        COUNT = "\(countURL.path)"
        try:
            n = int(open(COUNT).read().strip())
        except Exception:
            n = 0
        n += 1
        open(COUNT, "w").write(str(n))
        sys.stdout.write('{"ready": true}\\n'); sys.stdout.flush()
        def read_exact(k):
            b = b""
            while len(b) < k:
                c = sys.stdin.buffer.read(k - len(b))
                if not c: return None
                b += c
            return b
        while True:
            h = read_exact(8)
            if h is None: break
            rid, cnt = struct.unpack("<II", h)
            read_exact(cnt * 4)
            if n == 1:
                sys.stdout.write(json.dumps({"id": rid, "text": "ok"}) + "\\n")
                sys.stdout.flush()
            else:
                time.sleep(120)
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let status = ParakeetStatus(pythonPath: "/usr/bin/python3", workerScriptPath: scriptURL.path, modelSnapshotPath: dir.path)
        let transcriber = ParakeetTranscriber(statusProvider: { status }, launchAttemptsLimit: 3)

        // Launch #1 succeeds (resets launchAttempts to 0).
        #expect(await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 5, requestTimeoutSeconds: 2) == "ok")
        // Simulate worker swap by shutting down cleanly so launch #2 hangs.
        await transcriber.shutdown()
        // Timeout #1 (consecutiveTimeouts=1 <= maxRecoverableTimeouts=1): allows recovery launch #3.
        #expect(await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 5, requestTimeoutSeconds: 0.25) == nil)
        // Timeout #2 (consecutiveTimeouts=2 > 1): must cap launchAttempts at limit so no #4 launch occurs.
        #expect(await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 5, requestTimeoutSeconds: 0.25) == nil)
        #expect(await transcriber.transcribe(samples: oneSecondOfSilence, readyWaitSeconds: 0.2, requestTimeoutSeconds: 0.25) == nil)
        let launches = Int((try? String(contentsOf: countURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "0") ?? 0
        #expect(launches == 3)
        await transcriber.shutdown()
    }

    @Test("CoreGraphicsInputDriver.validatedOpenURL matches SafetyGate spotify and http(s) policy")
    func validatedOpenURLParity() {
        #expect(CoreGraphicsInputDriver.validatedOpenURL("https://example.com") != nil)
        #expect(CoreGraphicsInputDriver.validatedOpenURL("spotify:home") != nil)
        #expect(CoreGraphicsInputDriver.validatedOpenURL("spotify:search:jazz") != nil)
        #expect(CoreGraphicsInputDriver.validatedOpenURL("file:///etc/passwd") == nil)
        #expect(CoreGraphicsInputDriver.validatedOpenURL("javascript:alert(1)") == nil)
        #expect(CoreGraphicsInputDriver.validatedOpenURL("spotify:other:foo") == nil)
        #expect(CoreGraphicsInputDriver.validatedOpenURL("spotify:search:bad\nline") == nil)
    }

    @Test("benign labels in the same languages stay low risk",
          arguments: [
              "Guardar", "Abrir", "Buscar", "Siguiente", "Cancelar",
              "Enregistrer", "Ouvrir", "Rechercher", "Suivant", "Annuler",
              "Speichern", "Öffnen", "Suchen", "Weiter", "Abbrechen",
              "Salvează", "Deschide", "Caută", "Următorul", "Anulează",
              "Save", "Open", "Search", "Next", "Cancel",
          ])
    func benignLabelsStayLow(label: String) {
        #expect(clickRisk(label) == .low)
    }
}
