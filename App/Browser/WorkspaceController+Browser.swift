import AppKit
import GlassmuxCore

/// `glassmux browser …`: socket requests that drive browser panes. Runs on
/// the main actor; the socket thread waits for the answer.
extension WorkspaceController {
    /// Largest text a command returns, well under the socket's 8 MiB cap.
    private static let maxText = 2 << 20

    func handleBrowser(_ r: BrowserRequest) async -> Response {
        if r.action == .open { return await openBrowserPane(r) }
        let pane: PaneID
        switch list.resolveBrowser(pane: r.pane, caller: r.caller) {
        case let .success(p): pane = p
        case let .failure(error): return .failure(error)
        }
        guard let browser = browsers[pane] else {
            return .failure("browser pane \(pane) isn't ready yet; try again", code: BrowserErrorCode.noBrowser)
        }
        do {
            var result = try await perform(r, on: browser)
            if r.snapshotAfter == true {
                await browser.settle()
                result.text = try await snapshotText(browser, interactive: false)
            }
            result.url = result.url ?? browser.currentURL
            result.title = result.title ?? browser.title
            return Response(ok: true, browser: result)
        } catch let error as GlassmuxError {
            return .failure(error)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func openBrowserPane(_ r: BrowserRequest) async -> Response {
        // Beside the caller's own pane when an agent asks; otherwise beside
        // the focused pane of the caller's (or the selected) workspace.
        let caller = r.caller.flatMap { $0.isEmpty ? nil : $0 }
        var beside: PaneID?
        if let caller {
            if let hit = list.agent(named: caller) {
                beside = hit.pane
            } else if let ws = list.workspace(named: caller) {
                beside = ws.focused
            } else {
                return .failure("no agent or workspace named \(caller)")
            }
        }
        // Agents never take focus unless they ask; a person at the CLI does.
        let focus = r.focus ?? (caller == nil)
        guard let pane = list.openBrowser(r.split ?? .right, url: r.url ?? "", beside: beside, focus: focus),
            let ws = list.workspace(containing: pane)
        else {
            return .failure("no workspace to open a browser in; open one first (⌘T)")
        }
        let before = 0
        makeBrowser(pane, in: ws.id, url: r.url ?? "")
        render()
        guard let browser = browsers[pane] else { return .failure("could not open the browser") }
        _ = await browser.waitForLoad(after: before, timeout: 15)
        if let error = browser.lastLoadError {
            return Response(
                ok: true, error: "opened, but the page didn't load: \(error)",
                browser: BrowserResult(pane: pane, url: browser.currentURL, title: browser.title))
        }
        return Response(ok: true, browser: BrowserResult(pane: pane, url: browser.currentURL, title: browser.title))
    }

    private func perform(_ r: BrowserRequest, on browser: WebPane) async throws -> BrowserResult {
        let pane = browser.id
        switch r.action {
        case .open:
            preconditionFailure("handled by openBrowserPane")

        case .navigate, .back, .forward, .reload:
            let before = browser.settledLoads
            switch r.action {
            case .navigate:
                guard let url = r.url, browser.load(url) else { throw GlassmuxError("\(r.url ?? "") isn't a URL") }
            case .back:
                guard browser.navigateBack() else { throw GlassmuxError("there's no page to go back to") }
            case .forward:
                guard browser.navigateForward() else { throw GlassmuxError("there's no page to go forward to") }
            default:
                browser.reloadPage()
            }
            let timeout = TimeInterval(r.timeoutMs ?? 15_000) / 1000
            guard await browser.waitForLoad(after: before, timeout: timeout) else {
                throw GlassmuxError(
                    "the page is still loading after \(Int(timeout))s; check it with snapshot or wait --load-state load",
                    code: BrowserErrorCode.timeout)
            }
            if let error = browser.lastLoadError { throw GlassmuxError("couldn't load the page: \(error)") }
            return BrowserResult(pane: pane)

        case .snapshot:
            return BrowserResult(pane: pane, text: try await snapshotText(browser, interactive: r.interactive == true))

        case .get:
            switch r.property ?? .url {
            case .url: return BrowserResult(pane: pane, text: browser.currentURL)
            case .title: return BrowserResult(pane: pane, text: browser.title)
            case .text:
                let text = try await script(browser, "return __glassmux.text(selector)", ["selector": r.selector ?? ""])
                return BrowserResult(pane: pane, text: Self.capped(text as? String ?? ""))
            case .html:
                let html = try await script(browser, "return __glassmux.html(selector)", ["selector": r.selector ?? ""])
                return BrowserResult(pane: pane, text: Self.capped(html as? String ?? ""))
            }

        case .screenshot:
            let url = r.path.map { URL(fileURLWithPath: $0) } ?? Self.defaultScreenshotURL(pane: pane)
            let written = try await browser.screenshot(to: url)
            return BrowserResult(pane: pane, path: written.path)

        case .console:
            return BrowserResult(pane: pane, console: browser.consoleEntries)

        case .click:
            _ = try await script(browser, "__glassmux.click(ref)", ["ref": r.ref ?? ""])
            return BrowserResult(pane: pane)
        case .fill:
            _ = try await script(browser, "__glassmux.fill(ref, text)", ["ref": r.ref ?? "", "text": r.text ?? ""])
            return BrowserResult(pane: pane)
        case .type:
            _ = try await script(browser, "__glassmux.type(text)", ["text": r.text ?? ""])
            return BrowserResult(pane: pane)
        case .press:
            _ = try await script(browser, "__glassmux.press(key)", ["key": r.key ?? ""])
            return BrowserResult(pane: pane)
        case .scroll:
            let text = try await script(
                browser, "return __glassmux.scroll(direction, pixels)",
                ["direction": r.direction?.rawValue ?? "down", "pixels": r.pixels ?? 0])
            return BrowserResult(pane: pane, text: text as? String)
        case .eval:
            do {
                let value = try await browser.evaluate(r.script ?? "")
                return BrowserResult(pane: pane, value: JSONValue(any: value))
            } catch {
                throw GlassmuxError("JavaScript error: \(error.message)", code: BrowserErrorCode.scriptFailed)
            }

        case .wait:
            guard let condition = r.wait else { throw GlassmuxError("wait for what?") }
            let timeoutMs = r.timeoutMs ?? BrowserRequest.defaultTimeoutMs
            let deadline = Date().addingTimeInterval(TimeInterval(timeoutMs) / 1000)
            while true {
                if try await isMet(condition, browser) { return BrowserResult(pane: pane) }
                if Date() > deadline {
                    throw GlassmuxError(
                        "timed out after \(timeoutMs) ms waiting for \(Self.describe(condition))",
                        code: BrowserErrorCode.timeout)
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func isMet(_ condition: BrowserRequest.WaitCondition, _ browser: WebPane) async throws -> Bool {
        switch condition.kind {
        case .urlContains:
            return browser.currentURL.contains(condition.value)
        case .loadState where browser.webView.isLoading:
            return false
        default:
            // Mid-navigation the old document is gone; just look again.
            let met = try? await browser.agent(
                "return __glassmux.check(kind, value)", ["kind": condition.kind.rawValue, "value": condition.value])
            return (met as? Bool) ?? false
        }
    }

    private static func describe(_ c: BrowserRequest.WaitCondition) -> String {
        switch c.kind {
        case .selector: return "an element matching \(c.value)"
        case .text: return "the text \"\(c.value)\""
        case .urlContains: return "a URL containing \(c.value)"
        case .loadState: return "load state \(c.value)"
        }
    }

    private func snapshotText(_ browser: WebPane, interactive: Bool) async throws -> String {
        do {
            let text = try await browser.agent("return __glassmux.snapshot(interactive)", ["interactive": interactive])
            return Self.capped(text as? String ?? "")
        } catch {
            throw GlassmuxError(
                "snapshot failed (\(error.message)); try glassmux browser get text body",
                code: BrowserErrorCode.scriptFailed)
        }
    }

    /// Run an agent-script call, mapping its errors to what the CLI shows.
    private func script(_ browser: WebPane, _ body: String, _ arguments: [String: Any]) async throws -> Any? {
        do {
            return try await browser.agent(body, arguments)
        } catch {
            if error.stale { throw GlassmuxError(error.message, code: BrowserErrorCode.staleRef) }
            if error.message.contains("__glassmux") {
                throw GlassmuxError(
                    "the page isn't ready (it may still be loading); try again, or wait --load-state load",
                    code: BrowserErrorCode.scriptFailed)
            }
            throw GlassmuxError(error.message, code: BrowserErrorCode.scriptFailed)
        }
    }

    private static func capped(_ text: String) -> String {
        guard text.utf8.count > maxText else { return text }
        return String(text.utf8.prefix(maxText)).map { $0 + "\n… (cut at 2 MB)" } ?? ""
    }

    private static func defaultScreenshotURL(pane: PaneID) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("glassmux-browser-\(pane)-\(formatter.string(from: Date())).png")
    }
}
