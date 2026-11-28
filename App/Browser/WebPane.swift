import AppKit
import GlassmuxCore
import WebKit

/// One browser pane: a slim header (back, forward, reload, URL field) over
/// a `WKWebView`. Each pane has its own non-persistent data store, so pages
/// never see the user's Safari cookies or logins, and nothing outlives the
/// pane. Only the URL is remembered (by the model, for session restore).
@MainActor
final class WebPane: NSObject {
    static let headerHeight: CGFloat = 30

    let id: PaneID
    /// What the pane container lays out. Never re-parented.
    let view: WebPaneView
    let webView: GlassmuxWebView
    private let header = NSView()
    private let addressField = NSTextField()
    private let backButton: NSButton
    private let forwardButton: NSButton
    private let reloadButton: NSButton
    private let closeButton: NSButton
    private var observations: [NSKeyValueObservation] = []

    var title: String { webView.title ?? "" }
    /// The page shown, or the one that failed to load.
    private(set) var currentURL: String

    var onFocus: (() -> Void)?
    var onTitleChange: (() -> Void)?
    var onURLChange: ((String) -> Void)?
    var onClose: (() -> Void)?

    /// Page loads that finished or failed; commands wait for it to move.
    private(set) var settledLoads = 0
    /// Why the last load failed, until the next one starts.
    private(set) var lastLoadError: String?
    private var showingErrorPage = false
    /// The address last asked for. WebKit puts `url` back to the previous
    /// page before reporting a failure, so errors name this instead.
    private var requestedURL: String?
    /// What the page logged, oldest first (capped).
    private(set) var consoleEntries: [ConsoleEntry] = []
    static let consoleLimit = 500

    init(id: PaneID, url: String) {
        self.id = id
        currentURL = url
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let scripts = config.userContentController
        scripts.addUserScript(
            WKUserScript(
                source: PageScripts.agent, injectionTime: .atDocumentStart, forMainFrameOnly: true,
                in: .defaultClient))
        scripts.addUserScript(
            WKUserScript(
                source: PageScripts.console, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        let relay = ConsoleRelay()
        scripts.add(relay, contentWorld: .page, name: "glassmuxConsole")
        webView = GlassmuxWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        view = WebPaneView(frame: NSRect(x: 0, y: 0, width: 400, height: 300 + Self.headerHeight))
        backButton = Self.button("chevron.left", "Back")
        forwardButton = Self.button("chevron.right", "Forward")
        reloadButton = Self.button("arrow.clockwise", "Reload")
        closeButton = Self.button("xmark", "Close Browser (⌘W)")
        super.init()
        relay.pane = self
        buildViews()
        observe()
        if url.isEmpty {
            webView.loadHTMLString(Self.blankPage, baseURL: nil)
        } else {
            load(url)
        }
    }

    private static func button(_ symbol: String, _ label: String) -> NSButton {
        let b = NSButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
            target: nil, action: nil)
        b.bezelStyle = .accessoryBarAction
        b.isBordered = false
        b.toolTip = label
        return b
    }

    private func buildViews() {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true  // pinch to zoom
        // Right-click → Inspect Element, for whoever is debugging the page.
        webView.isInspectable = true
        webView.onFocus = { [weak self] in self?.onFocus?() }

        header.wantsLayer = true
        backButton.target = self
        backButton.action = #selector(goBack)
        forwardButton.target = self
        forwardButton.action = #selector(goForward)
        reloadButton.target = self
        reloadButton.action = #selector(reloadOrStop)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)

        addressField.placeholderString = "Enter a URL, like localhost:3000"
        addressField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        addressField.controlSize = .small
        addressField.bezelStyle = .roundedBezel
        addressField.lineBreakMode = .byTruncatingTail
        addressField.usesSingleLineMode = true
        addressField.cell?.isScrollable = true
        addressField.delegate = self
        addressField.target = self
        addressField.action = #selector(addressEntered)
        addressField.stringValue = currentURL

        let separator = NSBox()
        separator.boxType = .separator

        for v in [backButton, forwardButton, reloadButton, addressField, closeButton, separator] {
            header.addSubview(v)
        }
        view.header = header
        view.webView = webView
        view.separator = separator
        view.layoutHeader = { [weak self] in self?.layoutHeader() }
        view.addSubview(header)
        view.addSubview(webView)
        updateButtons()
    }

    private func layoutHeader() {
        let h = header.bounds.height
        var x: CGFloat = 6
        for b in [backButton, forwardButton, reloadButton] {
            b.frame = NSRect(x: x, y: (h - 22) / 2, width: 24, height: 22)
            x += 26
        }
        let closeX = header.bounds.width - 6 - 24
        closeButton.frame = NSRect(x: closeX, y: (h - 22) / 2, width: 24, height: 22)
        let fieldHeight: CGFloat = 22
        addressField.frame = NSRect(
            x: x + 4, y: (h - fieldHeight) / 2, width: max(closeX - x - 10, 40), height: fieldHeight)
        view.separator?.frame = NSRect(x: 0, y: 0, width: header.bounds.width, height: 1)
    }

    private func observe() {
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.urlDidChange() }
            },
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.onTitleChange?() }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateButtons() }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateButtons() }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateButtons() }
            },
        ]
    }

    private func urlDidChange() {
        // The blank page and error pages are HTML strings with no real URL.
        guard let url = webView.url?.absoluteString, url != "about:blank" else { return }
        setCurrentURL(url)
    }

    private func setCurrentURL(_ url: String) {
        guard url != currentURL else { return }
        currentURL = url
        if !isEditingAddress { addressField.stringValue = url }
        onURLChange?(url)
    }

    private func updateButtons() {
        backButton.isEnabled = webView.canGoBack
        forwardButton.isEnabled = webView.canGoForward
        let loading = webView.isLoading
        reloadButton.image = NSImage(
            systemSymbolName: loading ? "xmark" : "arrow.clockwise",
            accessibilityDescription: loading ? "Stop" : "Reload")
        reloadButton.toolTip = loading ? "Stop" : "Reload"
    }

    private var isEditingAddress: Bool { addressField.currentEditor() != nil }

    // MARK: - Actions

    /// Load what someone typed or passed in. Returns false for text that
    /// isn't an address (nothing changes then).
    @discardableResult
    func load(_ text: String) -> Bool {
        guard let normalized = BrowserAddress.normalize(text), let url = URL(string: normalized) else { return false }
        setCurrentURL(normalized)
        requestedURL = normalized
        addressField.stringValue = normalized
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
        return true
    }

    @objc private func closeClicked() { onClose?() }

    @objc private func goBack() { webView.goBack() }
    @objc private func goForward() { webView.goForward() }

    @objc private func reloadOrStop() {
        if webView.isLoading {
            webView.stopLoading()
        } else if webView.url == nil || webView.url?.absoluteString == "about:blank", !currentURL.isEmpty {
            load(currentURL)  // after an error page, retry the address
        } else {
            webView.reload()
        }
    }

    @objc private func addressEntered() {
        let text = addressField.stringValue
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return }
        if load(text) {
            view.window?.makeFirstResponder(webView)
        } else {
            NSSound.beep()
        }
    }

    /// Give the page keyboard focus, unless the user is typing in the URL
    /// field (a render must not yank them out of it).
    func focus() {
        guard let window = view.window else { return }
        if let responder = window.firstResponder as? NSView, responder.isDescendant(of: view) { return }
        window.makeFirstResponder(webView)
    }

    /// ⌘L: select the address so it can be typed over.
    func focusAddressBar() {
        guard let window = view.window else { return }
        window.makeFirstResponder(addressField)
        addressField.currentEditor()?.selectAll(nil)
    }

    func close() {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    // MARK: - Pages

    private static let blankPage = page(
        title: "New browser pane",
        body: "Type an address above (⌘L), or let an agent open one with <code>glassmux browser open</code>.")

    private static func errorPage(_ url: String, _ error: Error) -> String {
        page(
            title: "Can't open this page",
            body: "\(escape(error.localizedDescription))<br><code>\(escape(url))</code><br><br>"
                + "If it's a dev server, is it running? Press Reload to try again.")
    }

    private static func page(title: String, body: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark">
        <style>
        body { font: 13px -apple-system, sans-serif; color: #888; display: flex; height: 90vh;
               align-items: center; justify-content: center; text-align: center; margin: 0 2em; }
        h1 { font-size: 15px; font-weight: 600; color: CanvasText; }
        code { font: 12px ui-monospace, monospace; }
        </style>
        <div><h1>\(escape(title))</h1><p>\(body)</p></div>
        """
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

extension WebPane: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        if ["http", "https", "file", "about", "data", "blob"].contains(scheme) {
            decisionHandler(.allow)
            return
        }
        // mailto:, app links and the like belong to other apps, and only
        // when the user clicked them.
        if action.navigationType == .linkActivated, let url = action.request.url {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        showError(error)
    }

    func webView(_: WKWebView, didFail _: WKNavigation!, withError error: Error) {
        showError(error)
    }

    func webView(_: WKWebView, didStartProvisionalNavigation _: WKNavigation!) {
        if !showingErrorPage { lastLoadError = nil }
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) {
        requestedURL = nil
        if showingErrorPage {
            showingErrorPage = false
        } else {
            settledLoads += 1
        }
    }

    private func showError(_ error: Error) {
        let ns = error as NSError
        // Cancelled: the user (or a new navigation) interrupted it.
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain", ns.code == 102 { return }  // frame load interrupted (downloads)
        let failed =
            (ns.userInfo[NSURLErrorFailingURLStringErrorKey] as? String)
            ?? (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? requestedURL ?? currentURL
        lastLoadError = "\(error.localizedDescription) (\(failed))"
        settledLoads += 1
        showingErrorPage = true
        webView.loadHTMLString(Self.errorPage(failed, error), baseURL: nil)
        setCurrentURL(failed)
        addressField.stringValue = failed
    }

    /// Links that ask for a new window open in this pane instead.
    func webView(
        _ webView: WKWebView, createWebViewWith _: WKWebViewConfiguration, for action: WKNavigationAction,
        windowFeatures _: WKWindowFeatures
    ) -> WKWebView? {
        if let url = action.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }
}

extension WebPane: NSTextFieldDelegate {
    func controlTextDidBeginEditing(_: Notification) {
        onFocus?()
    }

    /// Escape in the URL field puts the current address back and returns
    /// to the page.
    func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        addressField.stringValue = currentURL
        view.window?.makeFirstResponder(webView)
        return true
    }
}

/// Header on top, page below. Flipped so the header sits at y = 0.
final class WebPaneView: NSView {
    var header: NSView?
    var webView: NSView?
    var separator: NSView?
    var layoutHeader: (() -> Void)?

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let (top, rest) = bounds.divided(atDistance: WebPane.headerHeight, from: .minYEdge)
        header?.frame = top
        webView?.frame = rest
        layoutHeader?()
    }

    override func resizeSubviews(withOldSize _: NSSize) {
        needsLayout = true
    }
}

/// Tells its pane when it takes keyboard focus (a click in the page), so
/// the model's focused pane follows.
final class GlassmuxWebView: WKWebView {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus?() }
        return took
    }

    /// WebKit's tracking area covers the whole view, so it also hears moves
    /// over a split divider lying on top of the page's edge, and resets the
    /// cursor there: the resize cursor never shows and the split looks fixed.
    /// Moves over anything above the page aren't the page's.
    override func mouseMoved(with event: NSEvent) {
        if let root = window?.contentView?.superview,
            let hit = root.hitTest(root.convert(event.locationInWindow, from: nil)), !hit.isDescendant(of: self)
        {
            return
        }
        super.mouseMoved(with: event)
    }

    /// ⌘+ / ⌘- / ⌘0 zoom the page. They aren't menu items because in a
    /// terminal the same keys change Ghostty's font size, and the terminal
    /// view takes them before the menu bar would.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self) else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods == .command || mods == [.command, .shift] else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "=", "+": pageZoom = BrowserZoom.zoomIn(from: pageZoom)
        case "-", "_": pageZoom = BrowserZoom.zoomOut(from: pageZoom)
        case "0" where mods == .command: pageZoom = 1
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

// MARK: - Driving the page (glassmux browser …)

extension WebPane {
    struct ScriptError: Error {
        var message: String
        var stale: Bool
    }

    /// Call one of the agent script's functions in its isolated world.
    func agent(_ body: String, _ arguments: [String: Any] = [:]) async throws(ScriptError) -> Any? {
        do {
            return try await webView.callAsyncJavaScript(
                body, arguments: arguments, in: nil, contentWorld: .defaultClient)
        } catch {
            throw Self.scriptError(error)
        }
    }

    /// Run the caller's JavaScript in the page's own world, so it sees the
    /// page's globals. Values come back as JSON-compatible data.
    func evaluate(_ code: String) async throws(ScriptError) -> Any? {
        let body = """
            const value = await (0, eval)(code);
            if (value === undefined) return null;
            if (value instanceof Node) return value.outerHTML ? value.outerHTML.slice(0, 2000) : String(value);
            try { return JSON.parse(JSON.stringify(value)); } catch (e) { return String(value); }
            """
        do {
            return try await webView.callAsyncJavaScript(body, arguments: ["code": code], in: nil, contentWorld: .page)
        } catch {
            throw Self.scriptError(error)
        }
    }

    private static func scriptError(_ error: Error) -> ScriptError {
        let ns = error as NSError
        var message =
            (ns.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? ns.localizedDescription
        if message.hasPrefix("Error: ") { message.removeFirst(7) }
        if message.hasPrefix("STALE:") { return ScriptError(message: String(message.dropFirst(6)), stale: true) }
        return ScriptError(message: message, stale: false)
    }

    /// Wait until a load that started after `settledLoads` was `before`
    /// finishes (or fails), up to `timeout` seconds. Returns false on timeout.
    func waitForLoad(after before: Int, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while settledLoads <= before {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// Let a click or key press start its navigation, then wait for it.
    func settle(timeout: TimeInterval = 10) async {
        let before = settledLoads
        try? await Task.sleep(for: .milliseconds(150))
        if webView.isLoading { _ = await waitForLoad(after: before, timeout: timeout) }
    }

    func navigateBack() -> Bool { webView.goBack() != nil }
    func navigateForward() -> Bool { webView.goForward() != nil }
    func reloadPage() { reloadOrStopIfIdle() }

    private func reloadOrStopIfIdle() {
        if webView.url == nil || webView.url?.absoluteString == "about:blank", !currentURL.isEmpty {
            load(currentURL)
        } else {
            webView.reload()
        }
    }

    func screenshot(to url: URL) async throws -> URL {
        let image = try await webView.takeSnapshot(configuration: nil)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
            let png = bitmap.representation(using: .png, properties: [:])
        else { throw GlassmuxError("could not encode the screenshot") }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
        return url
    }

    fileprivate func record(level: String, message: String) {
        consoleEntries.append(ConsoleEntry(level: level, message: message, at: Date()))
        if consoleEntries.count > Self.consoleLimit {
            consoleEntries.removeFirst(consoleEntries.count - Self.consoleLimit)
        }
    }
}

/// Receives console messages. Separate from `WebPane` because the content
/// controller holds its handlers strongly.
private final class ConsoleRelay: NSObject, WKScriptMessageHandler {
    weak var pane: WebPane?

    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let text = body["message"] as? String else { return }
        let level = (body["level"] as? String) ?? "log"
        MainActor.assumeIsolated { pane?.record(level: level, message: text) }
    }
}
