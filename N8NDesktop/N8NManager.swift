import Foundation
import Combine
import Darwin
import os.log

private let log = Logger(subsystem: "com.einfacheli.n8n-desktop", category: "N8NManager")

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

    // ~/Library/Application Support/N8NDesktop/
    private var installDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("N8NDesktop", isDirectory: true)
    }

    // Gebündeltes Node.js
    private var nodeBin: URL { installDir.appendingPathComponent("node/bin/node") }
    private var npmCLI: URL  { installDir.appendingPathComponent("node/lib/node_modules/npm/bin/npm-cli.js") }

    // n8n lokales Package-Verzeichnis
    private var n8nDir: URL   { installDir.appendingPathComponent("n8n") }
    private var n8nScript: URL { n8nDir.appendingPathComponent("node_modules/n8n/bin/n8n") }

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
            do {
                try self.npmInstall(isUpdate: true)
                self.launchN8N()
            } catch {
                self.setState(.error(error.localizedDescription))
            }
        }
    }

    // MARK: - Setup

    private func setup() {
        log.info("=== setup() start ===")
        log.info("installDir: \(self.installDir.path)")
        log.info("nodeBin exists: \(FileManager.default.fileExists(atPath: self.nodeBin.path))")
        log.info("n8nScript exists: \(FileManager.default.fileExists(atPath: self.n8nScript.path))")
        log.info("isAppleSilicon: \(self.isAppleSilicon)")

        do {
            if !FileManager.default.fileExists(atPath: nodeBin.path) {
                log.info("Node.js not found — starting download (v\(self.nodeVersion))")
                setState(.installing, message: "Node.js wird heruntergeladen…")
                try downloadNode()
                log.info("Node.js download+extract complete. nodeBin exists: \(FileManager.default.fileExists(atPath: self.nodeBin.path))")
            } else {
                log.info("Node.js already present, skipping download")
            }

            if !FileManager.default.fileExists(atPath: n8nScript.path) {
                log.info("n8n not found — starting npm install")
                setState(.installing, message: "n8n wird installiert (kann einige Minuten dauern)…")
                try npmInstall(isUpdate: false)
                log.info("npm install complete. n8nScript exists: \(FileManager.default.fileExists(atPath: self.n8nScript.path))")
            } else {
                log.info("n8n already present, skipping install")
            }

            launchN8N()
        } catch {
            log.error("setup() failed: \(error.localizedDescription)")
            setState(.error(error.localizedDescription))
        }
    }

    // MARK: - Node.js Download

    private func downloadNode() throws {
        let arch = isAppleSilicon ? "arm64" : "x64"
        let tarName = "node-v\(nodeVersion)-darwin-\(arch).tar.gz"
        let urlString = "https://nodejs.org/dist/v\(nodeVersion)/\(tarName)"
        guard let url = URL(string: urlString) else { throw err("Ungültige Node.js URL") }

        log.info("Downloading Node.js from: \(urlString)")

        let sem = DispatchSemaphore(value: 0)
        var tmpURL: URL?
        var dlErr: Error?
        var httpStatus = 0

        let task = URLSession.shared.downloadTask(with: url) { u, resp, e in
            tmpURL = u
            dlErr = e
            httpStatus = (resp as? HTTPURLResponse)?.statusCode ?? 0
            log.info("Download task finished — HTTP \(httpStatus), tmpURL: \(u?.path ?? "nil"), error: \(e?.localizedDescription ?? "none")")
            sem.signal()
        }
        task.resume()
        log.info("Download task started, waiting…")
        sem.wait()
        log.info("Download semaphore released")

        if let e = dlErr { throw e }
        guard let tmp = tmpURL else { throw err("Download-Datei nicht gefunden (HTTP \(httpStatus))") }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
        log.info("Downloaded to tmp: \(tmp.path), size: \(fileSize) bytes")

        let nodeDir = installDir.appendingPathComponent("node")
        log.info("Removing old nodeDir if exists: \(nodeDir.path)")
        try? FileManager.default.removeItem(at: nodeDir)
        try FileManager.default.createDirectory(at: nodeDir, withIntermediateDirectories: true)
        log.info("nodeDir created")

        log.info("Running tar -xzf \(tmp.path) → \(nodeDir.path)")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", tmp.path, "--strip-components=1", "-C", nodeDir.path]
        let tarOut = Pipe()
        tar.standardOutput = tarOut
        tar.standardError  = tarOut
        try tar.run()
        tar.waitUntilExit()
        let tarLog = String(data: tarOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        log.info("tar exit: \(tar.terminationStatus), output: \(tarLog)")

        guard tar.terminationStatus == 0 else {
            throw err("Node.js entpacken fehlgeschlagen (exit \(tar.terminationStatus))\n\(tarLog)")
        }

        // Smoke-test: node --version
        let vproc = Process()
        vproc.executableURL = nodeBin
        vproc.arguments = ["--version"]
        vproc.environment = buildEnv()
        let vPipe = Pipe()
        vproc.standardOutput = vPipe
        vproc.standardError  = vPipe
        try? vproc.run()
        vproc.waitUntilExit()
        let vOut = String(data: vPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        log.info("node --version exit: \(vproc.terminationStatus), output: \(vOut.trimmingCharacters(in: .whitespacesAndNewlines))")
        if vproc.terminationStatus != 0 {
            throw err("node binary nicht ausführbar (exit \(vproc.terminationStatus)): \(vOut)")
        }
    }

    // MARK: - npm install (lokal, kein --global)

    private func npmInstall(isUpdate: Bool) throws {
        log.info("npmInstall(isUpdate: \(isUpdate))")
        log.info("  nodeBin: \(self.nodeBin.path), exists: \(FileManager.default.fileExists(atPath: self.nodeBin.path))")
        log.info("  npmCLI:  \(self.npmCLI.path), exists: \(FileManager.default.fileExists(atPath: self.npmCLI.path))")
        log.info("  n8nDir:  \(self.n8nDir.path)")

        guard FileManager.default.fileExists(atPath: nodeBin.path) else {
            throw err("Node.js binary nicht gefunden")
        }
        guard FileManager.default.fileExists(atPath: npmCLI.path) else {
            throw err("npm CLI nicht gefunden unter \(npmCLI.path)")
        }

        try FileManager.default.createDirectory(at: n8nDir, withIntermediateDirectories: true)

        let pkg = """
        {
          "name": "n8n-desktop",
          "private": true,
          "dependencies": { "n8n": "latest" }
        }
        """
        try pkg.write(to: n8nDir.appendingPathComponent("package.json"),
                      atomically: true, encoding: .utf8)
        log.info("package.json written")

        let env = buildEnv()
        log.info("PATH for npm: \(env["PATH"] ?? "nil")")

        let proc = Process()
        proc.executableURL = nodeBin
        proc.arguments = [
            npmCLI.path,
            isUpdate ? "update" : "install",
            "--no-fund", "--no-audit", "--loglevel", "info",
        ]
        proc.currentDirectoryURL = n8nDir
        proc.environment = env
        log.info("Launching: \(self.nodeBin.path) \(proc.arguments!.joined(separator: " "))")

        // stdout → live in statusMessage, stderr → Puffer für Fehlerdiagnose
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError  = errPipe

        var stderrBuf = ""
        let lock = NSLock()

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            for raw in s.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }
                // Nur sinnvolle Zeilen zeigen
                let show: String?
                if line.hasPrefix("npm warn") || line.hasPrefix("npm notice") { continue }
                else if line.contains("added ") && line.contains("package") { show = "✓ \(line)" }
                else if line.contains("GET") && line.contains("registry.npmjs") {
                    // "npm http fetch GET 200 https://registry.npmjs.org/n8n/-/n8n-1.2.3.tgz"
                    let pkg = line.components(separatedBy: "/").last?
                        .replacingOccurrences(of: ".tgz", with: "") ?? line
                    show = "↓ \(pkg)"
                }
                else if line.hasPrefix("npm info timing") { continue }
                else if line.hasPrefix("npm info") { show = line.replacingOccurrences(of: "npm info ", with: "") }
                else { show = line }

                if let msg = show {
                    DispatchQueue.main.async { self.statusMessage = msg }
                }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            lock.lock(); stderrBuf += s; lock.unlock()
            // Stderr auch in Xcode-Konsole
            for line in s.components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { log.warning("npm stderr: \(t)") }
            }
        }

        try proc.run()
        log.info("npm process launched, pid: \(proc.processIdentifier)")
        proc.waitUntilExit()
        log.info("npm process finished, exit: \(proc.terminationStatus)")

        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil

        // Verzeichnisinhalt nach Install loggen
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: n8nDir.path)) ?? []
        log.info("n8nDir contents after install: \(contents)")
        let modulesContents = (try? FileManager.default.contentsOfDirectory(
            atPath: n8nDir.appendingPathComponent("node_modules").path
        ))?.prefix(10) ?? []
        log.info("node_modules (first 10): \(Array(modulesContents))")
        log.info("n8nScript exists: \(FileManager.default.fileExists(atPath: self.n8nScript.path))")

        guard proc.terminationStatus == 0 else {
            let details = lock.withLock { stderrBuf }.trimmingCharacters(in: .whitespacesAndNewlines)
            throw err("npm install fehlgeschlagen (exit \(proc.terminationStatus))\n\n\(details)")
        }

        guard FileManager.default.fileExists(atPath: n8nScript.path) else {
            throw err("n8n binary nach Installation nicht gefunden:\n\(n8nScript.path)")
        }
    }

    // MARK: - n8n starten

    private func launchN8N() {
        log.info("launchN8N() — n8nScript: \(self.n8nScript.path)")
        log.info("n8nScript exists: \(FileManager.default.fileExists(atPath: self.n8nScript.path))")

        guard FileManager.default.fileExists(atPath: n8nScript.path) else {
            log.error("n8n script not found at \(self.n8nScript.path)")
            setState(.error("n8n script nicht gefunden:\n\(n8nScript.path)"))
            return
        }

        setState(.starting, message: "n8n wird gestartet…")

        let proc = Process()
        // node <n8n-script> start  → kein Shebang-Problem, kein PATH-Lookup
        proc.executableURL = nodeBin
        proc.arguments = [n8nScript.path, "start"]
        proc.environment = buildEnv()

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError  = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in _ = h.availableData }

        do {
            try proc.run()
            log.info("n8n process launched, pid: \(proc.processIdentifier)")
            n8nProcess = proc
            pollUntilReady()
        } catch {
            log.error("Failed to launch n8n: \(error.localizedDescription)")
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
                let body   = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if status == 200 && !body.hasPrefix("Cannot GET") {
                    self.setState(.running, message: "n8n läuft auf Port \(self.port)")
                } else {
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) { attempt() }
                }
            }.resume()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { attempt() }
    }

    // MARK: - Helpers

    private func buildEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let nodeBinPath = installDir.appendingPathComponent("node/bin").path
        env["PATH"] = "\(nodeBinPath):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["N8N_PORT"]           = String(port)
        env["N8N_HOST"]           = "localhost"
        env["N8N_PROTOCOL"]       = "http"
        env["N8N_SECURE_COOKIE"]  = "false"
        env["N8N_RUNNERS_ENABLED"] = "true"
        // n8n data dir explizit setzen
        env["N8N_USER_FOLDER"] = installDir.appendingPathComponent("data").path
        return env
    }

    private func setState(_ newState: AppState, message: String? = nil) {
        DispatchQueue.main.async {
            self.state = newState
            if let msg = message { self.statusMessage = msg }
        }
    }

    private func err(_ msg: String) -> NSError {
        NSError(domain: "N8NDesktop", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
    }
}
