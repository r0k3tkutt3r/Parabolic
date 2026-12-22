import AppKit
import ParabolicKit
import Testing
import WebKit
@testable import AgentBrowser

private let site = Task {
    try await TestSite { request in
        switch request.path {
        case "/": .page("Home", "<h1>Welcome</h1><p hidden>secret</p><a href='/next'>Next  page</a> <a href='/next' target=_blank>New window</a>")
        case "/next": .page("Next", "<p>Second page</p>")
        case "/hang": nil
        case "/file": TestSite.Response(type: "application/zip", body: "zip")
        case "/search": .page("Results", "<p>You searched \(request.query)</p>")
        case "/login": TestSite.Response(headers: ["Set-Cookie: user=\(request.query); Max-Age=600; Path=/"], body: "<title>In</title>ok")
        case "/me": .page("Me", "I am \(request.cookie ?? "nobody")")
        case "/csp":
            TestSite.Response(headers: ["Content-Security-Policy: default-src 'none'; script-src 'none'"], body: "<title>Strict</title><button>Go</button>")
        case "/odd": .page("Odd", """
            <label><input type=checkbox style="display:none"> I agree</label>
            <svg width=50 height=50><g role=button aria-label=Bar onclick="document.title='bar'"><rect width=50 height=50 /></g></svg>
            <form action=/search><input name=n aria-label=Name><button name=action value=login>Go</button></form>
            """)
        case "/form": .page("Form", """
            <form action=/search>
              <label for=q>Query</label><input id=q name=q value=old>
              <input type=password name=p aria-label=Password value=hunter2>
              <select name=s aria-label=Size><option>Small<option value=l>Large</select>
              <input type=checkbox aria-label=Agree checked><input type=number aria-label=Count>
              <button type=button disabled>Later</button><button style="display:none">Ghost</button>
            </form>
            <textarea aria-label=Notes></textarea><div contenteditable aria-label=Editor>draft</div>
            <div onclick="document.title='clicked'">Plain div</div>
            <button onclick="alert('Saved')">Save</button><button onclick="this.remove()">Vanish</button>
            <p id=log></p><div id=host></div>
            <script>
              q.addEventListener('input', () => log.textContent = 'heard ' + q.value);
              host.attachShadow({mode: 'open'}).innerHTML = '<button>Inside shadow</button>';
            </script>
            """)
        case "/hop": TestSite.Response(status: "302 Found", headers: ["Location: \(request.query)"])
        case "/link": .page("Link", "<a href='\(request.query)'>Away</a>")
        case "/late": .page("Late", "<script>setTimeout(() => location.href = '\(request.query)', 400)</script>Soon")
        case "/ask": .page("Ask", """
            <button style="position:fixed;inset:0;width:100%;height:100%" onclick="
              alert('hello'); document.title = [confirm('sure?'), prompt('name?', 'Ann')].join()">Ask</button>
            """)
        case "/upload": .page("Upload", """
            <input type=file multiple style="position:fixed;inset:0;width:100%;height:100%;opacity:0.5"
              onchange="document.title = [...this.files].map(f => f.name).join()">
            """)
        case "/get": .page("Get", "<a href='/report' style='position:fixed;inset:0'>Get</a>")
        case "/report": TestSite.Response(type: "application/zip", headers: ["Content-Disposition: attachment; filename=\"report.zip\""], body: "zip")
        case "/frames": .page("Frames", """
            <p>Top</p><button>Outer</button><iframe src="/inner"></iframe><iframe src="\(request.query)"></iframe>
            <iframe src="/inner" style="display:none"></iframe><iframe srcdoc="<p>Written here</p>"></iframe>
            <iframe sandbox srcdoc="<p>Boxed</p>"></iframe>
            """)
        case "/framed": .page("Framed", """
            <style>body { margin: 0 } iframe { position: fixed; inset: 0; width: 100%; height: 100%; border: 0 }</style>
            <iframe name="in" src="\(request.query)"></iframe><a href="http://127.0.0.1:\(request.query)/next" target="in">Fill</a>
            """)
        case "/greets": .page("Greets", "<script>setTimeout(() => alert('private'), 100)</script>Hi")
        case "/red": .page("Red", "<body style='background: rgb(255, 0, 0)'></body>")
        case "/inner": .page("Inner", "<p>Inside</p><button onclick=\"this.textContent = 'Pressed'\">Deep</button><input aria-label=Field>")
        default: TestSite.Response(status: "404 Not Found", body: "<title>Missing</title>no such page")
        }
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentBrowserTests {
    private func browser(_ patience: AgentBrowser.Patience = .init()) -> AgentBrowser {
        AgentBrowser(agent: AgentID(), store: .nonPersistent(), patience: patience)
    }

    private func failure(_ browser: AgentBrowser, _ action: BrowserAction) async -> String {
        do { return "no failure: " + (try await browser.perform(action)) } catch { return error.description }
    }

    /// The number the last snapshot gave an element.
    private func ref(_ line: String, in snapshot: String) throws -> Int {
        let found = try #require(snapshot.split(separator: "\n").first { $0.contains(line) }, "\(line) in \(snapshot)")
        return try #require(Int(found.dropFirst().prefix { $0 != "]" }))
    }

    @Test func anAgentOpensAndReadsAPage() async throws {
        let site = try await site.value, browser = browser()
        #expect(await failure(browser, .read) == "No page is open in your browser. Open one with browser_navigate.")
        #expect(try await browser.perform(.navigate(site.root)) == "Opened \(site.root), titled \"Home\".")
        let text = try await browser.perform(.read)
        #expect(text.hasPrefix("Home\n\(site.root)\n\nWelcome"))
        #expect(!text.contains("secret"), "only what is visible")
        #expect(try await browser.perform(.navigate(site.url("/none"))).contains("Missing"), "an error page is still a page")
        #expect(browser.canGoBack)
        browser.close()
    }

    @Test func clicksFollowLinksEvenToNewWindows() async throws {
        let site = try await site.value, browser = browser()
        for link in ["link \"Next page\"", "link \"New window\""] {
            _ = try await browser.perform(.navigate(site.root))
            let ref = try ref(link, in: try await browser.perform(.snapshot))
            #expect(try await browser.perform(.click(ref: ref)) == "Clicked \(link).\nNow on \(site.url("/next")), titled \"Next\".")
            #expect(await failure(browser, .click(ref: ref)) == "There is no element [\(ref)] on this page. Take a new browser_snapshot.")
        }
        browser.close()
    }

    @Test func aSnapshotListsWhatCanBeUsed() async throws {
        let site = try await site.value, browser = browser()
        _ = try await browser.perform(.navigate(site.url("/form")))
        let lines = try await browser.perform(.snapshot).split(separator: "\n").dropFirst(2)
        #expect(lines == [
            "[1] textbox \"Query\" (holds \"old\")", "[2] password \"Password\" (filled)",
            "[3] menu \"Size\" (is \"Small\"; options \"Small\", \"Large\")", "[4] checkbox \"Agree\" (checked)",
            "[5] number \"Count\"", "[6] button \"Later\" (disabled)", "[7] textbox \"Notes\"",
            "[8] textbox \"Editor\" (holds \"draft\")", "[9] clickable \"Plain div\"", "[10] button \"Save\"",
            "[11] button \"Vanish\"", "[12] button \"Inside shadow\"",
        ])
        browser.close()
    }

    @Test func anAgentFillsInAForm() async throws {
        let site = try await site.value, browser = browser()
        _ = try await browser.perform(.navigate(site.url("/form")))
        _ = try await browser.perform(.snapshot)
        #expect(try await browser.perform(.type(ref: 3, text: "Large")) == "Picked \"Large\" in menu \"Size\".")
        #expect(await failure(browser, .type(ref: 3, text: "Huge")) == "menu \"Size\" has no option \"Huge\".")
        #expect(await failure(browser, .type(ref: 5, text: "many")) == "number \"Count\" didn't accept that text.")
        #expect(await failure(browser, .type(ref: 10, text: "x")) == "button \"Save\" doesn't take text. Use browser_click.")
        #expect(await failure(browser, .click(ref: 6)) == "Element [6] is disabled.")
        _ = try await browser.perform(.type(ref: 7, text: "one\ntwo\n"))
        #expect(try await browser.perform(.eval("document.querySelector('textarea').value")) == "one\ntwo\n")
        _ = try await browser.perform(.type(ref: 8, text: "final"))
        #expect(try await browser.perform(.eval("document.querySelector('[contenteditable]').innerText")) == "final")
        #expect(try await browser.perform(.click(ref: 10))
                == "Clicked button \"Save\".\nThe page showed a dialog, which was dismissed: \"Saved\"")
        _ = try await browser.perform(.click(ref: 11))
        #expect(await failure(browser, .click(ref: 11)) == "Element [11] is gone from the page. Take a new browser_snapshot.")
        _ = try await browser.perform(.type(ref: 1, text: "new"))
        #expect(try await browser.perform(.read).contains("heard new"), "the page hears the change")
        #expect(try await browser.perform(.type(ref: 1, text: "cats\n")).contains("pressed Return"))
        #expect(try await browser.perform(.read).contains("You searched q=cats&p=hunter2&s=l"))
        browser.close()
    }

    @Test(arguments: [
        ("1 + 1", "2"), ("document.title;", "Form"), ("const a = 2; return a * 3", "6"), ("({a: [1]})", "{\n \"a\": [\n  1\n ]\n}"),
        ("Promise.resolve('later')", "later"), ("await new Promise(r => setTimeout(r, 20)); return 'waited'", "waited"),
        ("undefined", "undefined"), ("document.querySelector('label')", "<label for=\"q\">Query</label>"), ("1 // note", "1"),
    ]) func scriptsReturnTheirResult(js: String, result: String) async throws {
        let site = try await site.value, browser = browser()
        _ = try await browser.perform(.navigate(site.url("/form")))
        #expect(try await browser.perform(.eval(js)) == result)
        browser.close()
    }

    @Test func scriptsFailInWordsAndCanLeaveThePage() async throws {
        let site = try await site.value, browser = browser()
        _ = try await browser.perform(.navigate(site.url("/csp")))
        #expect(await failure(browser, .eval("nope()")).contains("Can't find variable: nope"))
        #expect(await failure(browser, .eval("1 +")).contains("SyntaxError"))
        #expect(try await browser.perform(.eval("document.title")) == "Strict", "a page that forbids scripts doesn't stop an agent's")
        #expect(try await browser.perform(.snapshot).contains("[1] button \"Go\""))
        #expect(try await browser.perform(.eval("location.href = '/next'")).contains("Now on \(site.url("/next"))"))
        browser.close()
    }

    @Test func aHiddenPageCanBePhotographed() async throws {
        let site = try await site.value, browser = browser()
        _ = try await browser.perform(.navigate(site.url("/form")))
        let path = try await browser.perform(.screenshot)
        let image = try #require(NSBitmapImageRep(data: try Data(contentsOf: URL(filePath: path))))
        #expect(image.pixelsWide % 1280 == 0 && image.pixelsHigh % 800 == 0)
        browser.close()
        #expect(!FileManager.default.fileExists(atPath: path), "a removed agent's screenshots go with it")
    }

    @Test func aPageThatDoesntOpenSaysWhy() async throws {
        let site = try await site.value, browser = browser(.init(page: .seconds(3), settling: .seconds(1)))
        let nobody = URL(string: "http://localhost:1/")!
        #expect(await failure(browser, .navigate(nobody)).hasPrefix("http://localhost:1/ didn't open: "))
        #expect(await failure(browser, .read).hasPrefix("http://localhost:1/ didn't open: "), "not the page before it")
        #expect(browser.address == nobody)
        #expect(browser.canGoBack == false)
        _ = try await browser.perform(.navigate(site.root))
        _ = await failure(browser, .navigate(nobody))
        #expect(browser.canGoBack, "to the page that is still there")
        browser.goBack()
        #expect(try await browser.perform(.read).contains("Welcome"))
        #expect(browser.address == site.root)
        #expect(try await browser.perform(.navigate(site.url("/hang"))) == "\(site.url("/hang")) hasn't answered yet. It's still loading.")
        #expect(await failure(browser, .read) == "\(site.url("/hang")) hasn't answered yet. Try again in a moment.",
                "not the page before it")
        #expect(try await browser.perform(.navigate(site.root)).contains("titled \"Home\""))
        browser.close()
    }

    @Test func whatThisBrowserCantOpenLeavesThePageAlone() async throws {
        let site = try await site.value, browser = browser(), file = site.url("/file")
        let refusal = "\(file) is a file to download, which this browser can't do."
        #expect(await failure(browser, .navigate(file)) == refusal)
        _ = try await browser.perform(.navigate(site.url("/form")))
        #expect(await failure(browser, .navigate(file)) == refusal)
        #expect(browser.load == .idle)
        _ = try await browser.perform(.eval("window.mark = 'same'"))
        #expect(try await browser.perform(.eval("location.href = '/file'; return 1")).contains(refusal))
        #expect(try await browser.perform(.eval("location.href = 'parabolic-test://x'; return 1"))
                .contains("This browser doesn't open parabolic-test: links."))
        _ = try await browser.perform(.eval("window.open('about:blank'); return 1"))
        #expect(try await browser.perform(.eval("mark")) == "same")
        #expect(browser.address == site.url("/form"))
        browser.close()
    }

    @Test func controlsThatArentPlainHTMLWorkToo() async throws {
        let site = try await site.value, browser = browser()
        _ = try await browser.perform(.navigate(site.url("/odd")))
        let snapshot = try await browser.perform(.snapshot)
        #expect(snapshot.hasSuffix("[1] checkbox \"I agree\"\n[2] button \"Bar\"\n[3] textbox \"Name\"\n[4] button \"Go\""))
        _ = try await browser.perform(.click(ref: 1))
        _ = try await browser.perform(.click(ref: 2))
        #expect(try await browser.perform(.eval("[document.querySelector('input').checked, document.title].join()")) == "true,bar")
        #expect(try await browser.perform(.type(ref: 3, text: "x\n")).contains("/search?n=x&action=login"),
                "Return goes through the submit button")
        browser.close()
    }

    @Test func aSlowScriptDoesntCostThePage() async throws {
        let site = try await site.value, browser = browser(.init(script: .seconds(1)))
        _ = try await browser.perform(.navigate(site.root))
        // Kept, or WebKit may collect the promise and end the script early.
        #expect(await failure(browser, .eval("await new Promise(done => window.done = done)")) == "The script didn't finish within 1 seconds.")
        #expect(try await browser.perform(.read).contains("Welcome"))
        browser.close()
    }

    @Test func aHungPageDoesntHoldTheAgent() async throws {
        let site = try await site.value, browser = browser(.init(probe: .seconds(1), script: .seconds(1)))
        _ = try await browser.perform(.navigate(site.root))
        let process = try #require(AgentBrowser.contentProcess(of: browser.webView))
        #expect(await failure(browser, .eval("while (true) {}")).contains("stopped responding"))
        #expect(await failure(browser, .read).contains("stopped responding"))
        #expect(try await browser.perform(.navigate(site.url("/next"))) == "Opened \(site.url("/next")), titled \"Next\".")
        #expect(try await browser.perform(.read).contains("Second page"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(kill(process, 0) != 0, "its script would run on")
        browser.close()
    }

    @Test func twoAgentsHoldSeparateLoginsThatOutliveTheBrowser() async throws {
        let site = try await site.value
        let ann = AgentID(), bob = AgentID()
        var visited: [URL] = []
        var browsers = [ann, bob].map { AgentBrowser(agent: $0, restoring: nil) { visited.append($0) } }
        _ = try await browsers[0].perform(.navigate(site.url("/login?ann")))
        _ = try await browsers[1].perform(.navigate(site.url("/login?bob")))
        for (browser, name) in zip(browsers, ["ann", "bob"]) {
            _ = try await browser.perform(.navigate(site.url("/me")))
            #expect(try await browser.perform(.read).hasSuffix("I am user=\(name)"))
        }
        #expect(visited.map(\.path) == ["/login", "/login", "/me", "/me"])
        browsers.forEach { $0.close() }

        browsers = [AgentBrowser(agent: ann, restoring: site.url("/me")) { _ in }]
        #expect(try await browsers[0].perform(.read).hasSuffix("I am user=ann"), "the page from before a relaunch, still logged in")
        browsers[0].close()
        browsers = []
        for agent in [ann, bob] { await AgentBrowsers.removeData(of: agent) }
        let left = await WKWebsiteDataStore.allDataStoreIdentifiers
        #expect(!left.contains(ann.raw) && !left.contains(bob.raw))
    }

    @Test func removingDataBeforeOpeningABrowser() async {
        await #expect(processExitsWith: .success) {
            await AgentBrowsers.removeData(of: AgentID())
        }
    }

    @Test func aPaneBorrowsTheBrowserWithoutReloadingIt() async throws {
        let site = try await site.value, browser = browser()
        _ = try await browser.perform(.navigate(site.url("/form")))
        _ = try await browser.perform(.eval("window.mark = 'same'"))
        let backstage = browser.webView.superview, pane = NSView(), other = NSView()
        pane.addSubview(browser.webView)
        other.addSubview(browser.webView)
        browser.hide(from: pane)
        #expect(browser.webView.superview === other, "a pane that lost it can't take it away")
        browser.hide(from: other)
        #expect(browser.webView.superview === backstage)
        #expect(try await browser.perform(.eval("mark")) == "same")
        browser.close()
    }
}

/// A gate where `127.0.0.1` stands for a site that isn't on this Mac.
@MainActor private final class Gate {
    var allowed: Set<String> = ["localhost"]
    var grants = false
    var delay = Duration.zero
    private(set) var asked: [BrowserAction] = []

    var gate: SiteGate {
        SiteGate(allows: { self.allowed.contains($0.host() ?? "") }, ask: { action, url async throws(BridgeError) in
            if self.allowed.contains(url.host() ?? "") { return }
            self.asked.append(action)
            try? await Task.sleep(for: self.delay)
            guard self.grants else { throw BridgeError("No.") }
            self.allowed.insert(url.host() ?? "")
        })
    }
}

@MainActor @Suite(.timeLimit(.minutes(1)), .serialized) struct SiteGateTests {
    private let gate = Gate()

    private func open() async throws -> (AgentBrowser, TestSite, URL) {
        let site = try await site.value
        let browser = AgentBrowser(agent: AgentID(), store: .nonPersistent(), gate: gate.gate)
        return (browser, site, URL(string: "http://127.0.0.1:\(site.root.port!)/next")!)
    }

    private func failure(_ browser: AgentBrowser, _ action: BrowserAction) async -> String {
        do { return "no failure: " + (try await browser.perform(action)) } catch { return error.description }
    }

    private func settled(_ browser: AgentBrowser) async throws {
        while browser.load == .loading { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func aPageElsewhereOpensOnlyOnceAllowed() async throws {
        let (browser, site, away) = try await open()
        _ = try await browser.perform(.navigate(site.root))
        #expect(gate.asked.isEmpty)
        #expect(await failure(browser, .navigate(away)) == "No.")
        #expect(try await browser.perform(.read).contains("Welcome"), "the page before it is still there")
        gate.grants = true
        #expect(try await browser.perform(.navigate(away)).hasPrefix("Opened \(away)"))
        #expect(try await browser.perform(.read).contains("Second page"))
        #expect(gate.asked == [.navigate(away), .navigate(away)], "once allowed, no more questions")
        browser.close()
    }

    @Test(arguments: ["redirect", "link", "script", "form"]) func everyOtherWayThereAsksToo(way: String) async throws {
        let (browser, site, away) = try await open()
        gate.delay = .milliseconds(600)
        func go() async -> String {
            switch way {
            case "redirect": return await failure(browser, .navigate(site.url("/hop?\(away)")))
            case "link":
                _ = await failure(browser, .navigate(site.url("/link?\(away)")))
                _ = await failure(browser, .snapshot)
                return await failure(browser, .click(ref: 1))
            default:
                _ = await failure(browser, .navigate(site.root))
                return await failure(browser, .eval(way == "script" ? "location.href = '\(away)'; return 1" : """
                    const form = document.createElement('form'); form.method = 'post'; form.action = '\(away)';
                    document.body.append(form); form.submit(); return 1
                    """))
            }
        }
        #expect(await go().contains("No."))
        #expect(gate.asked == [.navigate(away)])
        #expect(browser.webView.url != away)
        gate.grants = true
        #expect(await go().contains("\(away), titled \"Next\""))
        #expect(gate.asked.count == 2)
        browser.close()
    }

    @Test func whatHappensBetweenCallsIsRefusedAndReported() async throws {
        let (browser, site, away) = try await open()
        gate.grants = true
        _ = try await browser.perform(.navigate(site.root))
        _ = try await browser.perform(.eval("setTimeout(() => location.href = '\(away)', 400); return 1"))
        try await Task.sleep(for: .milliseconds(800))
        #expect(browser.webView.url == site.root)
        #expect(gate.asked.isEmpty)
        #expect(try await browser.perform(.eval("1")).contains("The page tried to open \(away), which needs the user's permission."))
        browser.close()
    }

    @Test func aScriptCantUseAFrameToGetThere() async throws {
        let (browser, site, away) = try await open()
        _ = try await browser.perform(.navigate(site.root))
        let script = "const f = document.createElement('iframe'); f.src = '\(away)'; document.body.append(f); return 1"
        #expect(try await browser.perform(.eval(script)).contains("No."))
        browser.close()
    }

    @Test func theUsersOwnBrowsingNeverAsksAndGrantsNothing() async throws {
        let (browser, site, away) = try await open()
        for page in [away, site.url("/hop?\(away)"), site.url("/late?\(away)")] {
            browser.open(page)
            try await settled(browser)
            try await Task.sleep(for: .milliseconds(700))
            try await settled(browser)
            #expect(browser.webView.url == away)
        }
        #expect(gate.asked.isEmpty)
        for action in [BrowserAction.read, .snapshot, .click(ref: 1), .type(ref: 1, text: ""), .eval("1"), .screenshot] {
            #expect(await failure(browser, action) == "No.")
        }
        #expect(gate.asked.count == 6)
        browser.close()
    }

    @Test func aFrameFromElsewhereIsNamedButNotShown() async throws {
        let (browser, site, away) = try await open()
        _ = try await browser.perform(.navigate(site.url("/frames?\(away)")))
        let hidden = try await browser.perform(.read)
        #expect(hidden.contains("--- Frame \(away) ---\nNot shown: it's from another site."))
        #expect(!hidden.contains("Second page"))
        #expect(gate.asked.isEmpty)
        gate.allowed.insert("127.0.0.1")
        #expect(try await browser.perform(.read).contains("--- Frame \(away) ---\nSecond page"))
        browser.close()
    }
}

extension SiteGateTests {
    private func middle(_ file: String) throws -> NSColor {
        let picture = try #require(NSBitmapImageRep(data: Data(contentsOf: URL(filePath: file))))
        return try #require(picture.colorAt(x: picture.pixelsWide / 2, y: picture.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    }

    @Test func aPictureLeavesOutFramesFromElsewhere() async throws {
        let (browser, site, away) = try await open()
        let red = URL(string: "/red", relativeTo: away)!.absoluteURL
        _ = try await browser.perform(.navigate(site.url("/framed?\(red)")))
        let without = try middle(try await browser.perform(.screenshot))
        #expect(without.greenComponent > 0.9, "blank")
        gate.allowed.insert("127.0.0.1")
        let with = try middle(try await browser.perform(.screenshot))
        #expect(with.redComponent > 0.9 && with.greenComponent < 0.3, "and it's put back afterwards")
        browser.close()
    }

    @Test func aLinkThatFillsAFrameAsksToo() async throws {
        let (browser, site, _) = try await open()
        _ = try await browser.perform(.navigate(site.url("/framed?\(site.root.port!)")))
        _ = try await browser.perform(.snapshot)
        #expect(try await browser.perform(.click(ref: 1)).contains("No."))
        #expect(gate.asked.count == 1)
        browser.close()
    }

    @Test func aPageThatDidntOpenAsksAboutItselfAlone() async throws {
        let (browser, site, away) = try await open()
        browser.open(away)
        try await settled(browser)
        browser.open(URL(string: "http://localhost:1/")!)
        try await settled(browser)
        #expect(await failure(browser, .read).hasPrefix("http://localhost:1/ didn't open"))
        #expect(gate.asked.isEmpty)
        _ = site
        browser.close()
    }

    @Test func whatTheUsersPagesTriedStaysTheirs() async throws {
        let (browser, site, _) = try await open()
        let dialog = URL(string: "http://127.0.0.1:\(site.root.port!)/greets")!
        browser.open(dialog)
        try await settled(browser)
        try await Task.sleep(for: .milliseconds(300))
        browser.open(site.root)
        try await settled(browser)
        #expect(try await browser.perform(.eval("1")) == "1")
        browser.open(site.url("/greets"))
        try await settled(browser)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await browser.perform(.eval("1")).contains("private"), "on a page it may see, it's told")
        browser.close()
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct FrameTests {
    @Test func framesAreReadAndUsedUnderTheirAddress() async throws {
        let site = try await site.value
        let browser = AgentBrowser(agent: AgentID(), store: .nonPersistent())
        _ = try await browser.perform(.navigate(site.url("/frames?/next")))
        let text = try await browser.perform(.read)
        #expect(text.hasPrefix("Frames\n\(site.url("/frames?/next"))\n\nTop"))
        #expect(text.components(separatedBy: "--- Frame \(site.url("/inner")) ---\nInside").count == 2, "the hidden one is left out")
        #expect(text.contains("--- Frame \(site.url("/next")) ---\nSecond page"))
        #expect(text.contains("--- Frame about:srcdoc ---\nWritten here"))
        #expect(!text.contains("Boxed"), "it could be from anywhere")

        let snapshot = try await browser.perform(.snapshot)
        #expect(snapshot.contains("[1] button \"Outer\""))
        #expect(snapshot.contains("--- Frame \(site.url("/inner")) ---\n[2] button \"Deep\"\n[3] textbox \"Field\""))
        #expect(try await browser.perform(.click(ref: 2)) == "Clicked button \"Deep\".")
        #expect(try await browser.perform(.type(ref: 3, text: "hi")) == "Typed into textbox \"Field\".")
        let after = try await browser.perform(.snapshot)
        #expect(after.contains("[2] button \"Pressed\"\n[3] textbox \"Field\" (holds \"hi\")"))
        _ = try await browser.perform(.navigate(site.url("/next")))
        #expect(try await !browser.perform(.read).contains("Frame"))
        browser.close()
    }
}

/// A person at the pane: a window with the browser in it, real mouse events, and what they answer.
@MainActor private final class Person {
    let browser: AgentBrowser
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
    let folder = FileManager.default.temporaryDirectory.appending(path: "parabolic-downloads-\(UUID().uuidString)")
    private(set) var questions: [PageQuestion] = []
    private(set) var picks = 0

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var answer: (PageQuestion) -> Void = { _ in }, pick: () -> Void = {}
        let file = folder.appending(path: "mine.txt")
        try Data("x".utf8).write(to: file)
        browser = AgentBrowser(agent: AgentID(), store: .nonPersistent(), dialogs: PageDialogs(
            ask: { question, _ in answer(question); return question.kind == .alert || question.kind == .confirm ? "" : "Bob" },
            pickFiles: { _, _, _ in pick(); return [file] }, downloads: folder))
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.orderBack(nil)
        answer = { [weak self] in self?.questions.append($0) }
        pick = { [weak self] in self?.picks += 1 }
    }

    func open(_ url: URL) async throws {
        browser.open(url)
        while browser.load == .loading { try await Task.sleep(for: .milliseconds(20)) }
        look()
    }

    func look() {
        browser.webView.frame = window.contentView!.bounds
        window.contentView!.addSubview(browser.webView)
    }

    func click() async throws {
        try await Task.sleep(for: .milliseconds(200))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: 100, y: 100), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { browser.webView.mouseDown(with: event) } else { browser.webView.mouseUp(with: event) }
        }
        try await Task.sleep(for: .milliseconds(700))
    }

    var files: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()) ?? [] }

    func leave() {
        browser.close()
        window.close()
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1)), .serialized) struct PersonTests {
    @Test func aPersonsClickShowsRealDialogs() async throws {
        let site = try await site.value, person = try Person()
        try await person.open(site.url("/ask"))
        try await person.click()
        #expect(person.questions.map(\.text) == ["hello", "sure?", "name?"])
        #expect(person.questions.map(\.kind) == [.alert, .confirm, .prompt(suggested: "Ann")])
        #expect(person.questions.allSatisfy { $0.host == "localhost" })
        #expect(person.browser.title == "true,Bob")
        person.leave()
    }

    @Test func anAgentsClickOrScriptNeverDoes() async throws {
        let site = try await site.value, person = try Person()
        try await person.open(site.url("/ask"))
        _ = try await person.browser.perform(.snapshot)
        #expect(try await person.browser.perform(.click(ref: 1)).contains("The page showed a dialog, which was dismissed: \"hello\""))
        #expect(person.browser.title == "false,")
        _ = try await person.browser.perform(.eval("setTimeout(() => alert('later'), 300); return 1"))
        try await person.click()
        #expect(person.questions.isEmpty, "a click on a page the agent ran a script on may set off what it left")
        #expect(person.browser.isHoldingBack)

        try await person.open(site.url("/next"))
        person.browser.goBack()
        try await Task.sleep(for: .milliseconds(500))
        try await person.click()
        #expect(person.questions.isEmpty, "going back brings the same page back")
        person.browser.reload()
        try await Task.sleep(for: .milliseconds(500))
        try await person.click()
        #expect(person.questions.count == 3, "a fresh copy is the user's")
        #expect(!person.browser.isHoldingBack)
        person.leave()
    }

    @Test func aHiddenPageShowsNone() async throws {
        let site = try await site.value, person = try Person()
        try await person.open(site.url("/ask"))
        person.browser.hide(from: person.window.contentView!)
        try await person.click()
        #expect(person.questions.isEmpty)
        person.leave()
    }

    @Test func aPersonPicksFilesAndAnAgentCant() async throws {
        let site = try await site.value, person = try Person()
        try await person.open(site.url("/upload"))
        try await person.click()
        #expect(person.picks == 1)
        #expect(person.browser.title == "mine.txt")
        _ = try await person.browser.perform(.snapshot)
        #expect(try await person.browser.perform(.click(ref: 1)).contains("The page asked for a file, which this browser can't give it."))
        #expect(person.picks == 1)
        person.leave()
    }

    @Test func aPersonsDownloadsLandInTheFolderAndAnAgentsDont() async throws {
        let site = try await site.value, person = try Person()
        try await person.open(site.url("/get"))
        try await person.click()
        try await person.click()
        #expect(person.files == ["mine.txt", "report 2.zip", "report.zip"])
        #expect(try String(contentsOf: person.folder.appending(path: "report.zip"), encoding: .utf8) == "zip")
        #expect(person.browser.webView.url == site.url("/get"))

        _ = try await person.browser.perform(.snapshot)
        #expect(try await person.browser.perform(.click(ref: 1)).contains("is a file to download, which this browser can't do."))
        _ = try await person.browser.perform(.eval("setTimeout(() => location.href = '/report', 300); return 1"))
        try await person.click()
        #expect(person.files.count == 3)
        person.browser.open(site.url("/report"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(person.files.count == 4, "an address the user typed is theirs whatever page they're on")
        person.leave()
    }
}

@Suite struct DownloadNameTests {
    @Test(arguments: [
        ("report.pdf", "report.pdf"), ("../../.zshrc", "-..-.zshrc"), (".zshrc", "zshrc"), ("a/b:c.txt", "a-b-c.txt"), ("", "download"),
        ("...", "download"), ("photo\u{202E}gnp.exe", "photognp.exe"), ("a\u{0}\nb.txt", "ab.txt"), ("  spaced.txt ", "spaced.txt"),
    ]) func suggestedNamesAreMadeSafe(suggested: String, safe: String) {
        #expect(DownloadName.safe(suggested) == safe)
    }

    @Test func aLongNameKeepsItsExtension() {
        let name = DownloadName.safe(String(repeating: "é", count: 400) + ".pdf")
        #expect(name.hasSuffix(".pdf"))
        #expect(name.utf8.count <= 240)
    }
}

@Suite struct WebAddressTests {
    @Test(arguments: [
        ("example.com/a?b=c", "https://example.com/a?b=c"), (" localhost:3000 ", "http://localhost:3000"),
        ("127.0.0.1:8080/x", "http://127.0.0.1:8080/x"), ("http://example.com", "http://example.com"),
        ("https://localhost", "https://localhost"), ("[::1]:80", "http://[::1]:80"), ("file:///etc/passwd", nil),
        ("javascript:alert(1)", nil), ("two words", nil), ("", nil),
        ("localhost:3000/?u=http://a.b", "http://localhost:3000/?u=http://a.b"),
    ]) func typedAddresses(typed: String, url: String?) {
        #expect(WebAddress.url(typed)?.absoluteString == url)
    }
}

@Suite struct AddressEntryTests {
    private let page = "https://example.com/"

    @Test func aRefusedAddressStaysForCorrectingAndExplainsItself() {
        var entry = AddressEntry(page: page)
        entry.type("two words")
        #expect(entry.submit() == nil)
        #expect(entry.text == "two words")
        #expect(entry.message?.contains("localhost:3000") == true)

        entry.follow(page: page)
        #expect(entry.text == "two words", "losing focus keeps it")
        entry.follow(page: "https://other.test/")
        #expect(entry.text == "two words", "so does a page that navigates meanwhile")
        entry.type("two words more")
        #expect(entry.message != nil, "still wrong, still explained")
    }

    @Test func aCorrectedAddressClearsTheMessageAndOpens() {
        var entry = AddressEntry(page: page)
        entry.type("nope nope")
        _ = entry.submit()
        entry.type("localhost:3000")
        #expect(entry.message == nil)
        #expect(entry.submit()?.absoluteString == "http://localhost:3000")
        #expect(entry.message == nil)
    }

    @Test func escapeBringsBackThePageAndDropsTheMessage() {
        var entry = AddressEntry(page: page)
        entry.type("file:///etc/passwd")
        _ = entry.submit()
        entry.cancel(page: page)
        #expect(entry.text == page)
        #expect(entry.message == nil)
        entry.follow(page: "https://next.test/")
        #expect(entry.text == "https://next.test/", "an accepted field follows the page again")
    }
}
