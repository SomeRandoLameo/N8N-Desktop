import Foundation
import Combine
import Darwin

class N8NManager: ObservableObject {
    static let shared = N8NManager()

    @Published private(set) var state: AppState = .starting
    @Published private(set) var statusMessage = "Wird initialisiert…"

    private var n8nProcess: Process?
    private let port = 5678
    private let nodeVersion = "20.18.1"

    enum AppState {
        case starting, running, installing, updating
        case error(String)
    }

    private var installDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("N8NDesktop", isDirectory: true)
    }

    private var nodeBin: URL { installDir.appendingPathComponent("node/bin/node") }
    private var npmCLI: URL { installDir.appendingPathComponent("node/lib/node_modules/npm/bin/npm-cli.js") }
    private var n8nBin: URL { installDir.appendingPathComponent("n8n/bin/n8n") }

    private var isAppleSilicon: Bool {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("hw.optional.arm64", &val, &size, nil, 0)
        return val == 1
    }

    private init() {}

    // MARK: - Public API

    func start() {
        DispatchQueue.global(qos: .userInitiated).async { self.setup() }
    }

    func stop() {
        n8nProcess?.terminate()
        n8nProcess = nil
    }

    func restart() {
        stop()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1) {
            self.launchN8N()
        }
    }

    func update() {
        if case .updating = state { return }
        setState(.updating, message: "n8n wird aktualisiert…")
        stop()
        DispatchQueue.global(qos: .userInitiated).async {
            self.installN8N(update: true)
            self.launchN8N()
        }
    }

    // MARK: - Setup

    private func setup() {
        if let sysN8N = findSystemN8N() {
            launchN8N(at: sysN8N)
            return
        }

        if FileManager.default.fileExists(atPath: n8nBin.path) {
            launchN8N()
            return
        }

        setState(.installing, message: "Node.js wird heruntergeladen…")
        do {
            try downloadNode()
            setState(.installing, message: "n8n wird installiert…")
            installN8N(update: false)
            launchN8N()
        } catch {
            setState(.error("Download fehlgeschlagen: \(error.localizedDescription)"))
        }
    }

    // MARK: - Node Download

    private func downloadNode() throws {
        let arch = isAppleSilicon ? "arm64" : "x64"
        let tarName = "node-v\(nodeVersion)-darwin-\(arch).tar.gz"
        guard let url = URL(string: "https://nodejs.org/dist/v\(nodeVersion)/\(tarName)") else {
            throw CocoaError(.fileNoSuchFile)
        }

        let semaphore = DispatchSemaphore(value: 0)
        var downloadedURL: URL?
        var downloadError: Error?

        URLSession.shared.downloadTask(with: url) { tmpURL, _, err in
            downloadedURL = tmpURL
            downloadError = err
            semaphore.signal()
        }.resume()
        semaphore.wait()

        if let err = downloadError { throw err }
        guard let tmpURL = downloadedURL else { throw CocoaError(.fileNoSuchFile) }

        let nodeDir = installDir.appendingPathComponent("node")
        try? FileManager.default.removeItem(at: nodeDir)
        try FileManager.default.createDirectory(at: nodeDir, withIntermediateDirectories: true)

        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", tmpURL.path, "--strip-components=1", "-C", nodeDir.path]
        try tar.run()
        tar.waitUntilExit()

        guard tar.terminationStatus == 0 else {
            throw NSError(domain: "N8NDesktop", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Entpacken fehlgeschlagen (exit \(tar.terminationStatus))"])
        }
    }

    // MARK: - npm install n8n

    private func installN8N(update: Bool) {
        let n8nPrefix = installDir.appendingPathComponent("n8n")
        try? FileManager.default.createDirectory(at: n8nPrefix, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = nodeBin
        proc.arguments = [npmCLI.path, "install", "-g",
                          update ? "n8n@latest" : "n8n",
                          "--prefix", n8nPrefix.path,
                          "--no-fund", "--no-audit"]
        proc.environment = buildEnv()

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let line = String(data: data, encoding: .utf8) else { return }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                DispatchQueue.main.async { self.statusMessage = trimmed }
            }
        }

        try? proc.run()
        proc.waitUntilExit()
    }

    // MARK: - Launch n8n

    private func launchN8N(at execURL: URL? = nil) {
        let url = execURL ?? n8nBin
        guard FileManager.default.fileExists(atPath: url.path) else {
            setState(.error("n8n binary nicht gefunden."))
            return
        }

        setState(.starting, message: "n8n wird gestartet…")

        let proc = Process()
        proc.executableURL = url
        proc.arguments = ["start"]
        proc.environment = buildEnv()

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData  // Pipe geleert halten damit der Prozess nicht blockiert
        }

        do {
            try proc.run()
            n8nProcess = proc
            pollUntilReady()
        } catch {
            setState(.error(error.localizedDescription))
        }
    }

    // MARK: - HTTP Polling

    private func pollUntilReady() {
        guard let url = URL(string: "http://localhost:\(port)/") else { return }
        let deadline = Date().addingTimeInterval(180)

        func attempt() {
            guard Date() < deadline else {
                setState(.running, message: "n8n läuft auf Port \(port)")
                return
            }
            URLSession.shared.dataTask(with: url) { [weak self] data, response, _ in
                guard let self else { return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if status == 200 && !body.hasPrefix("Cannot GET") {
                    self.setState(.running, message: "n8n läuft auf Port \(self.port)")
                } else {
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) { attempt() }
                }
            }.resume()
        }
        // Erste Prüfung nach 3 Sek – n8n braucht immer einen Moment
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { attempt() }
    }

    // MARK: - Helpers

    private func findSystemN8N() -> URL? {
        ["/opt/homebrew/bin/n8n", "/usr/local/bin/n8n"]
            .map { URL(fileURLWithPath: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func buildEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let nodeBinDir = installDir.appendingPathComponent("node/bin").path
        env["PATH"] = "\(nodeBinDir):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["N8N_PORT"] = String(port)
        env["N8N_HOST"] = "localhost"
        env["N8N_PROTOCOL"] = "http"
        env["N8N_SECURE_COOKIE"] = "false"
        env["N8N_RUNNERS_ENABLED"] = "true"
        return env
    }

    private func setState(_ newState: AppState, message: String? = nil) {
        DispatchQueue.main.async {
            self.state = newState
            if let msg = message { self.statusMessage = msg }
        }
    }
}
