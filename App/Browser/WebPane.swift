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
    private var observations: [NSKeyValueObservation] = []

    var title: String { webView.title ?? "" }
    /// The page shown, or the one that failed to load.
    private(set) var currentURL: String

    var onFocus: (() -> Void)?
    var onTitleChange: (() -> Void)?
    var onURLChange: ((String) -> Void)?

    init(id: PaneID, url: String) {
        self.id = id
        currentURL = url
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = GlassmuxWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        view = WebPaneView(frame: NSRect(x: 0, y: 0, width: 400, height: 300 + Self.headerHeight))
        backButton = Self.button("chevron.left", "Back")
        forwardButton = Self.button("chevron.right", "Forward")
        reloadButton = Self.button("arrow.clockwise", "Reload")
        super.init()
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

        for v in [backButton, forwardButton, reloadButton, addressField, separator] {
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
        let fieldHeight: CGFloat = 22
        addressField.frame = NSRect(
            x: x + 4, y: (h - fieldHeight) / 2, width: max(header.bounds.width - x - 12, 40), height: fieldHeight)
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
        addressField.stringValue = normalized
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
        return true
    }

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

    private func showError(_ error: Error) {
        let ns = error as NSError
        // Cancelled: the user (or a new navigation) interrupted it.
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain", ns.code == 102 { return }  // frame load interrupted (downloads)
        let failed = (ns.userInfo[NSURLErrorFailingURLStringErrorKey] as? String) ?? currentURL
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
}
