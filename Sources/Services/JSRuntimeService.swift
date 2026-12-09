import Foundation
import WebKit

/// Ejecutor de JavaScript en el dispositivo usando un WKWebView aislado.
/// Captura `console.log`, `console.error`, soporta `async/await` y devuelve el resultado al agente.
@MainActor
final class JSRuntimeService {
    static let shared = JSRuntimeService()

    private let webView: WKWebView

    private init() {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        self.webView = WKWebView(frame: .zero, configuration: config)
        self.webView.loadHTMLString("<!DOCTYPE html><html><body></body></html>", baseURL: nil)
    }

    func execute(_ code: String) async -> [String: Any] {
        let wrapper = """
        const __logs = [];
        const __origLog = console.log;
        const __origErr = console.error;
        console.log = (...args) => { __logs.push(args.map(a => typeof a === 'object' ? JSON.stringify(a) : String(a)).join(' ')); };
        console.error = (...args) => { __logs.push('[ERR] ' + args.map(a => typeof a === 'object' ? JSON.stringify(a) : String(a)).join(' ')); };
        try {
            const __fn = new Function('return (async () => { ' + code + ' })()');
            const __result = await __fn();
            console.log = __origLog;
            console.error = __origErr;
            return {
                ok: true,
                result: __result === undefined ? null : (typeof __result === 'object' ? JSON.stringify(__result) : String(__result)),
                logs: __logs.join('\\n')
            };
        } catch (e) {
            console.log = __origLog;
            console.error = __origErr;
            return {
                ok: false,
                error: e && e.message ? e.message : String(e),
                logs: __logs.join('\\n')
            };
        }
        """

        do {
            let value = try await webView.callAsyncJavaScript(
                wrapper,
                arguments: ["code": code],
                in: nil,
                contentWorld: .page
            )
            if let dict = value as? [String: Any] {
                return dict
            }
            return ["ok": true, "result": String(describing: value ?? "nil")]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }
}
