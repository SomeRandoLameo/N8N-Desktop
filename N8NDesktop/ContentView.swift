import SwiftUI
import WebKit

struct ContentView: View {
    @EnvironmentObject private var manager: N8NManager

    var body: some View {
        ZStack {
            switch manager.state {
            case .running:
                N8NWebView(url: URL(string: "http://localhost:\(5678)")!)
                    .ignoresSafeArea()
                    .transition(.opacity)

            case .starting, .installing, .updating:
                LoadingView(message: manager.statusMessage)

            case .error(let msg):
                ErrorView(message: msg) {
                    manager.start()
                }
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .animation(.easeInOut(duration: 0.3), value: isRunning)
    }

    private var isRunning: Bool {
        if case .running = manager.state { return true }
        return false
    }
}

// MARK: - WebView

struct N8NWebView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let prefs = WKPreferences()
        prefs.setValue(true, forKey: "developerExtrasEnabled")

        let config = WKWebViewConfiguration()
        config.preferences = prefs

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsMagnification = true
        webView.customUserAgent = "n8n-desktop/1.0 macOS"
        load(url, into: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func load(_ url: URL, into webView: WKWebView) {
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        webView.load(req)
    }

    class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            // n8n noch nicht bereit — kurz warten und neu laden
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                webView.reload()
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                webView.reload()
            }
        }
    }
}

// MARK: - Loading View

struct LoadingView: View {
    let message: String

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "network")
                .font(.system(size: 56, weight: .thin))
                .foregroundStyle(.secondary)

            ProgressView()
                .scaleEffect(1.2)

            Text(message)
                .font(.headline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }
}

// MARK: - Error View

struct ErrorView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 48, weight: .thin))
                .foregroundStyle(.orange)

            Text("n8n konnte nicht gestartet werden")
                .font(.title3.bold())

            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)

            if message.contains("npm install fehlgeschlagen") || message.contains("binary nicht gefunden") {
                ScrollView {
                    Text(message)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(maxWidth: 500, maxHeight: 120)
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(8)
            }

            Button("Erneut versuchen", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }
}
