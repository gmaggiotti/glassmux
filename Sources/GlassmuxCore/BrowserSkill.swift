import Foundation

/// The `glassmux-browser` skill: teaches an agent to drive its workspace's
/// browser pane. Installed into each Claude Code and Codex agent's
/// directory like the hooks, and git-excluded the same way. Both read the
/// same `SKILL.md` format, each from its own folder.
public enum BrowserSkill {
    /// Claude Code's project skills.
    public static let directory = ".claude/skills/glassmux-browser"
    /// Codex's project skills (it scans `.agents/skills` from the folder it
    /// runs in up to the repository root).
    public static let codexDirectory = ".agents/skills/glassmux-browser"
    public static var path: String { directory + "/SKILL.md" }
    public static var codexPath: String { codexDirectory + "/SKILL.md" }

    public static func install(in dir: URL, cli: String, at directory: String = directory) throws {
        let folder = dir.appendingPathComponent(directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try markdown(cli: cli).write(
            to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    }

    /// - Parameter cli: absolute path of the bundled CLI (it may not be on PATH).
    public static func markdown(cli: String) -> String {
        let g = "\(AgentWorkspace.shellQuote(cli)) browser"
        return """
            ---
            name: glassmux-browser
            description: Open, read and click through web pages in a browser pane inside glassmux, next to your terminal, while the user watches. Use it to check a dev server, reproduce a UI bug, or test a form or flow end to end.
            ---

            # Driving the glassmux browser

            You're running inside glassmux. It can show a browser pane in your workspace,
            and you drive it with the `glassmux browser` command. The user sees every
            step. Pages run in a private, throwaway browser session, so you're never
            logged in to the user's accounts.

            In the examples below, `gb` means:

            ```bash
            \(g)
            ```

            Write the full command every time. Don't define an alias.

            ## The loop: snapshot, act, snapshot

            1. **Open or reuse a browser.** Run `glassmux ls` first. If your workspace
               already lists a `browser` pane, reuse it with `gb navigate URL`. Otherwise
               run `gb open URL` once. It prints the new pane's id, and it doesn't take
               keyboard focus from the user.
            2. **Read the page:** `gb snapshot -i` lists what you can interact with, each
               with a ref:
               ```
               - textbox "Email" [ref=e2]
               - button "Submit" [ref=e5]
               ```
               Plain `gb snapshot` also shows headings, text and structure.
            3. **Act on a ref:** `gb click e5`, `gb fill e2 me@example.com`. Add
               `--snapshot-after` to get the new page in the same call.
            4. **Take a new snapshot after anything that changes the page.** Refs only
               last until the next snapshot or navigation. A stale ref fails with
               "take a new snapshot". When that happens, take one and use the new refs.
               Never guess refs.

            ## Commands

            | Goal | Command |
            | --- | --- |
            | Open a pane / go somewhere | `gb open URL`, `gb navigate URL`, `gb back`, `gb forward`, `gb reload` |
            | Read | `gb snapshot [-i]`, `gb get url`, `gb get title`, `gb get text [CSS]`, `gb get html [CSS]` |
            | Act | `gb click REF`, `gb fill REF TEXT`, `gb type TEXT`, `gb press KEY`, `gb scroll down [PX]` |
            | Wait | `gb wait --text TEXT`, `--selector CSS`, `--url-contains TEXT`, `--load-state load`, with `--timeout-ms N` |
            | Debug | `gb console` (logs and uncaught errors), `gb screenshot [PATH]` (then read the PNG), `gb eval JS` |

            - `fill` replaces a field's value. It works for text fields, text areas,
              selects (pass the option's text) and contenteditable elements. Use `click`
              for checkboxes, radio buttons and links.
            - `type` types into whatever has focus, character by character. Use it
              after a `click` when a field reacts to each key.
            - `press` takes Enter, Tab, Escape, Backspace, arrow keys or a single
              character, with modifiers like `Shift+Tab`. Enter in a form field submits
              the form.
            - Navigation commands wait for the page to load. After a click that loads
              a page, use `--snapshot-after` or `gb wait --url-contains …`.
            - Commands use the only browser in your workspace. If there are several,
              pass `--pane ID` (ids are listed by `glassmux ls`).
            - Add `--json` to any command for structured output. Failures have a
              `code`: `stale_ref`, `timeout`, `no_browser`, `script_failed` or
              `not_supported`.

            ## When things go wrong

            - **"can't reach glassmux … permission denied":** glassmux is running, but
              your commands run in a sandbox that blocks its socket. Ask to run the same
              command outside the sandbox (the user approves it). Don't tell the user
              glassmux isn't running.
            - **"couldn't load the page":** the dev server probably isn't running.
              Check your terminal or start it, then `gb reload`.
            - **A snapshot fails or looks empty** on a complex page: try
              `gb get text body`, or `gb screenshot` and read the image.
            - **A click does nothing:** take a new snapshot, because the element may
              have moved or changed. Clicks are DOM events, so a page that ignores
              synthetic events may need `gb eval` instead.
            - **Not possible here:** network mocking, request interception, tracing,
              file uploads, and Playwright or Puppeteer. The pane is a WebKit view with
              no DevTools protocol, and these commands answer `not_supported`.
            - Don't navigate to the user's real accounts or enter real credentials.
              The session is throwaway, and the user is watching.
            """
    }
}
