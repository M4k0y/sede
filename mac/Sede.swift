// Sede para Mac: ventana nativa (WKWebView) con el panel de la Sede (Makoy /sede). Arranca el servidor de ~/Makoy si hace falta.
import Cocoa
import WebKit

let home = FileManager.default.homeDirectoryForCurrentUser
let root = home.appendingPathComponent("Makoy")
let url = URL(string: "http://localhost:8765/sede?app=mac")!

final class AppDelegate: NSObject, NSApplicationDelegate, WKUIDelegate, WKNavigationDelegate, WKDownloadDelegate {
    var window: NSWindow!
    var web: WKWebView!
    var server: Process?
    private let serverQueue = DispatchQueue(label: "local.makoy.server.start")

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenu()
        let cfg = WKWebViewConfiguration()
        cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
        web = WKWebView(frame: .zero, configuration: cfg)
        web.uiDelegate = self; web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 860),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Sede"; window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 390, height: 600)
        window.contentView = web; window.center(); window.setFrameAutosaveName("Sede")
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        startServerIfNeeded { self.web.load(URLRequest(url: url)) }
    }

    func isUp() -> Bool {
        var ok = false; let s = DispatchSemaphore(value: 0)
        var r = URLRequest(url: URL(string: "http://localhost:8765/api/caps")!); r.timeoutInterval = 0.6
        URLSession.shared.dataTask(with: r) { _, resp, _ in ok = (resp as? HTTPURLResponse)?.statusCode == 200; s.signal() }.resume()
        s.wait(); return ok
    }

    func startServerIfNeeded(_ done: @escaping () -> Void) {
        serverQueue.async {
            if !self.isUp() {
                let p = Process()
                p.executableURL = root.appendingPathComponent(".venv/bin/python")
                p.arguments = ["-m", "uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8765", "--log-level", "warning"]
                p.currentDirectoryURL = root
                var env = ProcessInfo.processInfo.environment
                env["MAKOY_LAN"] = "1"; env["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
                for name in ["OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"] { env[name] = "1" }
                p.environment = env
                let log = home.appendingPathComponent("Documents/Makoy/makoy-app.log")
                if !FileManager.default.fileExists(atPath: log.path) {
                    FileManager.default.createFile(atPath: log.path, contents: nil)
                }
                if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); p.standardOutput = h; p.standardError = h }
                try? p.run(); self.server = p
                for _ in 0..<300 { if self.isUp() { break }; Thread.sleep(forTimeInterval: 0.1) }
            }
            DispatchQueue.main.async(execute: done)
        }
    }

    // La ventana se puede cerrar sin cortar el servicio ni perder el acceso a iCloud.
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        sender.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        startServerIfNeeded { self.web.reload() }
        return true
    }

    // Subir archivos (<input type=file>)
    // confirm(), alert() y prompt() de la web: sin esto WKWebView responde «no» en silencio
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = m; a.addButton(withTitle: "Aceptar"); a.addButton(withTitle: "Cancelar")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = m; a.addButton(withTitle: "Aceptar"); a.runModal(); completionHandler()
    }
    func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt p: String, defaultText d: String?, initiatedByFrame f: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let a = NSAlert(); a.messageText = p; a.addButton(withTitle: "Aceptar"); a.addButton(withTitle: "Cancelar")
        let t = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); t.stringValue = d ?? ""; a.accessoryView = t
        completionHandler(a.runModal() == .alertFirstButtonReturn ? t.stringValue : nil)
    }
    func webView(_ w: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame f: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = p.allowsMultipleSelection
        panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
    }
    // Micrófono para la voz en off
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(o.host == "localhost" ? .grant : .deny)
    }
    // Ventanas nuevas y enlaces externos: al navegador
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url { NSWorkspace.shared.open(u) }
        return nil
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if a.shouldPerformDownload { decisionHandler(.download); return }
        if let u = a.request.url, u.host != "localhost", a.navigationType == .linkActivated {
            NSWorkspace.shared.open(u); decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(r.canShowMIMEType ? .allow : .download)
    }
    func webView(_ w: WKWebView, navigationAction a: WKNavigationAction, didBecome d: WKDownload) { d.delegate = self }
    func webView(_ w: WKWebView, navigationResponse r: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = self }
    // Descargas: a la carpeta Descargas
    func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename name: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var dest = dir.appendingPathComponent(name); var i = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            let b = (name as NSString).deletingPathExtension, e = (name as NSString).pathExtension
            dest = dir.appendingPathComponent("\(b) \(i)" + (e.isEmpty ? "" : ".\(e)")); i += 1
        }
        completionHandler(dest)
    }
    func downloadDidFinish(_ d: WKDownload) { NSSound(named: "Glass")?.play() }

    func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Acerca de Sede", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Ocultar Sede", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Salir de Sede", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edición")
        edit.addItem(withTitle: "Deshacer", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Rehacer", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Pegar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Seleccionar todo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        let viewItem = NSMenuItem(); main.addItem(viewItem)
        let view = NSMenu(title: "Visualización")
        view.addItem(withTitle: "Recargar", action: #selector(reload), keyEquivalent: "r")
        view.addItem(withTitle: "Abrir en el navegador", action: #selector(openInBrowser), keyEquivalent: "")
        let mobile = view.addItem(withTitle: "Abrir en el móvil…", action: #selector(openOnMobile), keyEquivalent: "")
        mobile.target = self
        viewItem.submenu = view
        NSApp.mainMenu = main
    }
    @objc func reload() { startServerIfNeeded { self.web.reload() } }
    @objc func openOnMobile() {
        let links = URL(string: "http://localhost:8765/enlaces?app=sede")!
        startServerIfNeeded { self.web.load(URLRequest(url: links)) }
        window.makeKeyAndOrderFront(nil)
    }
    @objc func openInBrowser() { NSWorkspace.shared.open(URL(string: "http://localhost:8765")!) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
