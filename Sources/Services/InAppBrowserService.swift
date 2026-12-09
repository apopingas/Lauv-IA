import Foundation
import SwiftUI
import WebKit

/// Navegador In-App controlado por el agente (estilo Palvia) usando WKWebView.
@MainActor
final class InAppBrowserService: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = InAppBrowserService()

    @Published private(set) var currentURL: String = ""
    @Published private(set) var pageTitle: String = ""
    @Published private(set) var isLoading = false

    let webView: WKWebView
    private var navigationContinuation: CheckedContinuation<Void, Never>?

    private override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        super.init()
        self.webView.navigationDelegate = self
    }

    func navigate(to urlString: String) async throws -> [String: Any] {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
            ? trimmed
            : "https://\(trimmed)"
        guard let url = URL(string: normalized) else {
            throw BrowserError.message("URL inválida: \(urlString)")
        }

        isLoading = true
        webView.load(URLRequest(url: url))
        await waitForNavigation(timeoutSeconds: 15)

        currentURL = webView.url?.absoluteString ?? normalized
        pageTitle = webView.title ?? ""
        isLoading = false

        let text = try await extractText(maxChars: 4_000)
        return [
            "ok": true,
            "url": currentURL,
            "title": pageTitle,
            "preview": text
        ]
    }

    func getPageInfo() async throws -> [String: Any] {
        let js = """
        (() => {
            const links = Array.from(document.querySelectorAll('a[href]')).slice(0, 30).map((a, i) => ({
                index: i,
                text: (a.innerText || '').trim().slice(0, 80),
                href: a.href
            }));
            const inputs = Array.from(document.querySelectorAll('input, textarea, select')).slice(0, 20).map((el, i) => ({
                index: i,
                tag: el.tagName.toLowerCase(),
                type: el.type || '',
                name: el.name || el.id || '',
                placeholder: el.placeholder || ''
            }));
            const buttons = Array.from(document.querySelectorAll('button, [role="button"], input[type="submit"]')).slice(0, 20).map((b, i) => ({
                index: i,
                text: (b.innerText || b.value || '').trim().slice(0, 60)
            }));
            return JSON.stringify({
                url: location.href,
                title: document.title,
                links,
                inputs,
                buttons
            });
        })()
        """
        let raw = try await evalString(js)
        let data = Data(raw.utf8)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? ["raw": raw]
    }

    func extractText(selector: String? = nil, maxChars: Int = 12_000) async throws -> String {
        let sel = selector?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let js: String
        if sel.isEmpty {
            js = "(document.body && document.body.innerText ? document.body.innerText : '').slice(0, \(maxChars))"
        } else {
            let escaped = sel.replacingOccurrences(of: "'", with: "\\'")
            js = "(document.querySelector('\(escaped)')?.innerText || '').slice(0, \(maxChars))"
        }
        return try await evalString(js)
    }

    func click(selector: String) async throws -> [String: Any] {
        let escaped = selector.replacingOccurrences(of: "'", with: "\\'")
        let js = """
        (() => {
            const el = document.querySelector('\(escaped)') ||
              Array.from(document.querySelectorAll('a, button, [role="button"]'))
                .find(e => (e.innerText || '').toLowerCase().includes('\(escaped)'.toLowerCase()));
            if (!el) return JSON.stringify({ ok: false, error: 'Elemento no encontrado' });
            el.click();
            return JSON.stringify({ ok: true, clicked: (el.innerText || el.tagName).slice(0, 80) });
        })()
        """
        let raw = try await evalString(js)
        try? await Task.sleep(nanoseconds: 800_000_000)
        currentURL = webView.url?.absoluteString ?? currentURL
        pageTitle = webView.title ?? pageTitle
        return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? ["raw": raw]
    }

    func input(selector: String, text: String) async throws -> [String: Any] {
        let selEsc = selector.replacingOccurrences(of: "'", with: "\\'")
        let valEsc = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let js = """
        (() => {
            const el = document.querySelector('\(selEsc)');
            if (!el) return JSON.stringify({ ok: false, error: 'Campo no encontrado' });
            el.focus();
            el.value = '\(valEsc)';
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
            return JSON.stringify({ ok: true });
        })()
        """
        let raw = try await evalString(js)
        return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? ["raw": raw]
    }

    func scroll(direction: String, amount: Int = 600) async throws -> [String: Any] {
        let delta = direction.lowercased() == "up" ? -abs(amount) : abs(amount)
        let js = "window.scrollBy(0, \(delta)); JSON.stringify({ scrollY: window.scrollY });"
        let raw = try await evalString(js)
        return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? ["raw": raw]
    }

    func executeJS(_ script: String) async throws -> String {
        let result = try await webView.evaluateJavaScript(script)
        return String(describing: result ?? "undefined")
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        currentURL = webView.url?.absoluteString ?? currentURL
        pageTitle = webView.title ?? pageTitle
        isLoading = false
        navigationContinuation?.resume()
        navigationContinuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        navigationContinuation?.resume()
        navigationContinuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        navigationContinuation?.resume()
        navigationContinuation = nil
    }

    private func waitForNavigation(timeoutSeconds: Double) async {
        await withCheckedContinuation { continuation in
            self.navigationContinuation?.resume()
            self.navigationContinuation = continuation
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                if let pending = self.navigationContinuation {
                    self.navigationContinuation = nil
                    pending.resume()
                }
            }
        }
    }

    private func evalString(_ js: String) async throws -> String {
        let res = try await webView.evaluateJavaScript(js)
        return res as? String ?? String(describing: res ?? "")
    }

    private enum BrowserError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self {
            case .message(let t): return t
            }
        }
    }
}

/// Visor visual del Navegador In-App para que el usuario vea o tome el control en cualquier momento.
struct InAppBrowserSheet: View {
    @ObservedObject private var browser = InAppBrowserService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var urlInput = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("https://…", text: $urlInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .onSubmit {
                            Task { _ = try? await browser.navigate(to: urlInput) }
                        }

                    Button {
                        Task { _ = try? await browser.navigate(to: urlInput) }
                    } label: {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.title3)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                BrowserWebViewContainer(webView: browser.webView)
                    .ignoresSafeArea(edges: .bottom)
            }
            .navigationTitle(browser.pageTitle.isEmpty ? "Navegador" : browser.pageTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }
                    Button { browser.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .onAppear {
                urlInput = browser.currentURL
            }
            .onChange(of: browser.currentURL) { _, newVal in
                urlInput = newVal
            }
        }
    }
}

private struct BrowserWebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
