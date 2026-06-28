import Foundation
import Combine

@MainActor
class N8NManager: ObservableObject {
    static let shared = N8NManager()

    @Published var state: AppState = .starting
    @Published var statusMessage = "n8n wird gestartet…"

    private var process: Process?
    private let port = 5678
    private let defaultPATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    enum AppState {
        case starting
        case running
        case updating
        case error(String)
    }

    private init() {}

    func start() {
        guard process == nil else { return }
        state = .starting
        statusMessage = "n8n wird gestartet…"

        Task.detached(priority: .background) { [weak self] in
            await self?.launchN8N()
        }
    }

    func stop() {
        process?.terminate()
        process = nil
    }

    func restart() {
        stop()
        Task.detached(priority: .background) { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await self?.launchN8N()
        }
    }

    func update() {
        guard case .updating = state else {
            state = .updating
            statusMessage = "n8n wird aktualisiert…"
        }

        stop()

        Task.detached(priority: .background) { [weak self] in
            guard let self else { return }
            let npm = await self.findExecutable("npm")
            guard let npm else {
                await MainActor.run {
                    self.state = .error("npm nicht gefunden. Bitte Node.js installieren.")
                    self.statusMessage = "npm nicht gefunden"
                }
                return
            }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: npm)
            proc.arguments = ["install", "-g", "n8n@latest"]
            proc.environment = await self.buildEnvironment()

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe

            try? proc.run()
            proc.waitUntilExit()

            await self.launchN8N()
        }
    }

    private func launchN8N() async {
        let n8nPath = await findExecutable("n8n")

        guard let execPath = n8nPath else {
            state = .error("n8n nicht gefunden")
            statusMessage = "n8n nicht gefunden — bitte installieren: npm install -g n8n"
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: execPath)
        proc.arguments = ["start"]
        proc.environment = await buildEnvironment()

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            guard !data.isEmpty,
                  let line = String(data: data, encoding: .utf8) else { return }

            if line.contains("Editor is now accessible") || line.contains("n8n ready") || line.contains("Listening on") {
                Task { @MainActor in
                    self.state = .running
                    self.statusMessage = "n8n läuft auf Port \(self.port)"
                }
            }
        }

        do {
            try proc.run()
            process = proc

            // Fallback: Nach 8 Sekunden als laufend markieren, falls kein Log-Signal kommt
            Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if case .starting = self.state {
                    self.state = .running
                    self.statusMessage = "n8n läuft auf Port \(self.port)"
                }
            }
        } catch {
            state = .error(error.localizedDescription)
            statusMessage = "Fehler: \(error.localizedDescription)"
        }
    }

    private func findExecutable(_ name: String) async -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(NSHomeDirectory())/.npm-global/bin/\(name)",
            "\(NSHomeDirectory())/n8n/node_modules/.bin/\(name)",
        ]

        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return path
        }

        // which als Fallback
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["which", name]
        proc.environment = await buildEnvironment()
        let pipe = Pipe()
        proc.standardOutput = pipe
        try? proc.run()
        proc.waitUntilExit()

        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let path = output, !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            return path
        }
        return nil
    }

    private func buildEnvironment() async -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = defaultPATH + ":" + (env["PATH"] ?? "")
        env["N8N_PORT"] = String(port)
        env["N8N_HOST"] = "localhost"
        env["N8N_PROTOCOL"] = "http"
        env["N8N_SECURE_COOKIE"] = "false"
        return env
    }
}
