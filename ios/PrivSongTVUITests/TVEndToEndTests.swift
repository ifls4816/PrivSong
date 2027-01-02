import XCTest

/// The TV app driven by the remote against tests/media-server, which has to be running at
/// PRIVSONG_TEST_SERVER.
@MainActor
final class TVEndToEndTests: XCTestCase {
    private let app = XCUIApplication()
    private let remote = XCUIRemote.shared

    private func launch(_ kind: String) throws {
        continueAfterFailure = false
        guard let server = ProcessInfo.processInfo.environment["PRIVSONG_TEST_SERVER"] else {
            throw XCTSkip("PRIVSONG_TEST_SERVER isn't set")
        }
        app.launchEnvironment["PRIVSONG_TEST_SERVER"] = server
        app.launchEnvironment["PRIVSONG_TEST_KIND"] = kind
        app.launchEnvironment["PRIVSONG_TEST_NETEASE"] = server + "/netease"
        app.launch()
    }

    func testBrowsesAndPlaysFromFnosMusic() throws {
        try launch("fnos")
        signIn()
        keep("home")
        focus(app.buttons["library-songs"])
        Thread.sleep(forTimeInterval: 1)
        keep("home-tile")

        // The picks of the day, from the button above them.
        open("发现")
        focus(app.buttons["播放"])
        keep("discover")
        remote.press(.select)
        let elapsed = app.staticTexts["elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 20), "The player opens")
        wait("the song plays") { !["0:00", "0:01"].contains(elapsed.label) }
        XCTAssertTrue(app.buttons["第一句"].waitForExistence(timeout: 15), "Lyrics show")
        keep("player")

        // The remote's own play button pauses, once.
        remote.press(.playPause)
        wait("the song pauses") { self.app.buttons["play-pause"].label == "播放" }
        let paused = elapsed.label
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertEqual(elapsed.label, paused)
        remote.press(.playPause)
        wait("the song goes on") { elapsed.label != paused }

        // Back to the page it was started from.
        closePlayer()

        // Every part of the library is behind a tile on the first page.
        for (page, content) in [
            ("albums", "晨光"), ("artists", "林一"), ("playlists", "通勤"), ("songs", "36 首歌曲"),
            ("audiobooks", "长篇故事"), ("favorites", "霓虹"), ("folders", "林一")
        ] {
            openLibrary(page)
            XCTAssertTrue(element(containing: content).waitForExistence(timeout: 15), "\(page) shows \(content)")
            keep(page)
        }
        openLibrary("search")
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15), "The search page takes text")
        keep("search")

        open("设置")
        XCTAssertTrue(element(containing: "断开连接").waitForExistence(timeout: 15))
        XCTAssertFalse(element(containing: "主屏幕推荐不可用").exists, "The app and its extension share a folder")
        // What's said on the left is about the row that has the focus.
        press(.down, until: { self.element(containing: "从服务器重新读取").exists })
        press(.down, until: { self.element(containing: "无损直接播放原文件").exists })
        Thread.sleep(forTimeInterval: 1)
        keep("settings-quality")
        let choice = element(containing: "192 kbps")
        remote.press(.select)
        XCTAssertTrue(choice.waitForExistence(timeout: 10), "The choices show")
        Thread.sleep(forTimeInterval: 1)
        keep("settings-quality-choices")
        // The one that is set has the focus, so nothing changes.
        remote.press(.select)
        wait("choosing leads back") { !choice.exists }
        press(.down, until: { self.element(containing: "停止播放，并清除").exists })
        Thread.sleep(forTimeInterval: 1)
        keep("settings-sign-out")
    }

    /// Everything on the player page, with the pauses it takes to see it move: the recording of this
    /// test is what to look at after changing an animation.
    func testPlayerFollowsTheRemote() throws {
        try launch("fnos")
        signIn()
        openLibrary("albums")
        let album = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "晨光")).firstMatch
        focus(album)
        remote.press(.select)
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 15))
        press(.left, until: { self.app.buttons["播放"].hasFocus || self.app.buttons["随机"].hasFocus })
        focus(app.buttons["播放"])
        remote.press(.select)
        let elapsed = app.staticTexts["elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 20))
        // Long enough for the lyrics to move on a line, twice.
        wait("the lyrics have moved on") { self.seconds(elapsed) >= 11 }

        // Paused while the focus moves: on a slow machine a song of 20 s would be over before it gets there.
        remote.press(.playPause)
        wait("the song pauses") { self.app.buttons["play-pause"].label == "播放" }
        let first = playingTitle
        focus(app.buttons["下一首"])
        remote.press(.select)
        wait("the next song plays") { self.playingTitle != first && self.seconds(elapsed) >= 4 }
        remote.press(.playPause)
        wait("the next song pauses") { self.app.buttons["play-pause"].label == "播放" }
        focus(app.buttons["上一首"])
        remote.press(.select)
        wait("上一首 goes back a song at once") { self.playingTitle == first }
        Thread.sleep(forTimeInterval: 2)

        focus(app.buttons["play-pause"])
        remote.press(.select)
        Thread.sleep(forTimeInterval: 1.5)
        remote.press(.select)
        Thread.sleep(forTimeInterval: 1.5)

        // Paused, or on a slow machine the album would be over before all of this is.
        remote.press(.playPause)
        wait("the song pauses") { self.app.buttons["play-pause"].label == "播放" }
        focus(app.buttons["播放队列"])
        remote.press(.select)
        Thread.sleep(forTimeInterval: 2)
        keep("queue")
        // Either button opens what it stands for, or closes it to what was there before.
        let lyric = app.buttons["第一句"], queue = app.staticTexts["接下来播放"]
        func toggle(_ button: String, shows: (lyrics: Bool, queue: Bool), _ what: String) {
            focus(app.buttons[button])
            remote.press(.select)
            wait(what) { lyric.exists == shows.lyrics && queue.exists == shows.queue }
            Thread.sleep(forTimeInterval: 0.5)
        }
        toggle("播放队列", shows: (true, false), "the queue closes to the lyrics")
        toggle("歌词", shows: (false, false), "the lyrics close to the cover")
        keep("cover")
        toggle("播放队列", shows: (false, true), "the queue opens from the cover")
        // To see all of the queue it has to be gone through, so the way back is to the left, or the back button.
        let button = app.buttons["播放队列"]
        for way in [XCUIRemote.Button.left, .menu] {
            // In at the foot of it.
            press(.up, until: { !controlsHaveFocus }, most: 4)
            for _ in 0..<2 {
                remote.press(.up)
                Thread.sleep(forTimeInterval: 0.4)
            }
            XCTAssertFalse(controlsHaveFocus, "The remote is in the queue")
            if way == .left { keep("queue-focused") }
            // tvOS 27 may take the back button for what it shows of the song in a corner.
            press(way, until: { button.hasFocus }, most: 3)
        }
        XCTAssertTrue(queue.exists, "The page is still open")
        toggle("歌词", shows: (true, false), "the lyrics open from the queue")
        toggle("歌词", shows: (false, true), "the lyrics close to the queue")
        keep("queue-back")
        toggle("播放队列", shows: (false, false), "the queue closes to the cover")
        toggle("歌词", shows: (true, false), "the lyrics open from the cover")
        Thread.sleep(forTimeInterval: 1.5)
        // Up over the progress bar into the lyrics, which hold still for the remote.
        remote.press(.up)
        Thread.sleep(forTimeInterval: 1)
        remote.press(.up)
        Thread.sleep(forTimeInterval: 1.5)
        keep("lyrics-focused")
        closePlayer()
        Thread.sleep(forTimeInterval: 1.5)
        keep("album-playing")
    }

    /// What a clock like 0:07 says.
    private func seconds(_ clock: XCUIElement) -> Int {
        clock.label.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }

    private var playingTitle: String { app.staticTexts["playing-title"].firstMatch.label }

    /// With nothing on it to press yet, the page must still have the focus, or back leaves the app.
    func testGoesBackFromAPageThatIsLoading() throws {
        try launch("fnos")
        signIn()
        let server = try XCTUnwrap(ProcessInfo.processInfo.environment["PRIVSONG_TEST_SERVER"])
        _ = try Data(contentsOf: XCTUnwrap(URL(string: server + "/__mock__/slow?path=/folder-view/list&ms=20000")))
        defer { _ = URL(string: server + "/__mock__/slow").flatMap { try? Data(contentsOf: $0) } }
        openLibrary("folders")
        Thread.sleep(forTimeInterval: 3)
        keep("loading")
        remote.press(.menu)
        let tile = app.buttons["library-folders"]
        wait("the page before is back") { self.app.state == .runningForeground && tile.exists && tile.isHittable }
        XCTAssertFalse(element(containing: "Kite & Co").exists, "The folders had yet to come")
    }

    /// The cards on the home screen, which the extension makes of what the app has left for it.
    func testPlaysWhatIsPickedOnTheHomeScreen() throws {
        try launch("fnos")
        signIn()
        // Covers and all, the rows are written a moment after the library shows.
        Thread.sleep(forTimeInterval: 5)
        remote.press(.home)
        Thread.sleep(forTimeInterval: 3)
        // The simulator has one app of its own, Settings. It comes first, and ours is next to it.
        for _ in 0..<3 { remote.press(.left) }
        remote.press(.right)
        Thread.sleep(forTimeInterval: 8)
        keep("top-shelf")
        // Over the static image there would be nothing to move to, and the app would open without playing.
        remote.press(.up)
        Thread.sleep(forTimeInterval: 2)
        keep("top-shelf-card")
        remote.press(.select)
        let elapsed = app.staticTexts["elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 40), "The player opens")
        wait("the card's song plays") { !["0:00", "0:01"].contains(elapsed.label) }
        keep("top-shelf-player")
    }

    /// A real song has more lyrics than fit on the screen, and its queue may too. The remote has to get back to the
    /// controls from either, without going through them all.
    func testGetsBackToTheControlsFromLongLyrics() throws {
        try launch("fnos")
        signIn()
        // Rewind, the one with long lyrics.
        try start(withSong: "31a7b2078194af597fffd350b0aa0180")
        XCTAssertTrue(element(containing: "第 2 行").waitForExistence(timeout: 20), "The lyrics show")
        remote.press(.playPause)
        remote.press(.up)
        Thread.sleep(forTimeInterval: 0.5)
        remote.press(.up)
        Thread.sleep(forTimeInterval: 1)
        keep("long-lyrics")
        XCTAssertFalse(controlsHaveFocus, "The remote is in the lyrics")
        for _ in 0..<8 where !controlsHaveFocus {
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.5)
        }
        keep("long-lyrics-left")
        XCTAssertTrue(controlsHaveFocus, "The remote is back at the controls")
    }

    private var controlsHaveFocus: Bool {
        ["播放模式", "喜欢", "取消喜欢", "上一首", "播放", "暂停", "下一首", "歌词", "播放队列"].contains { app.buttons[$0].firstMatch.exists && app.buttons[$0].firstMatch.hasFocus }
            || app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND hasFocus == true", "播放进度")).firstMatch.exists
    }

    /// As a card on the home screen does.
    private func start(withSong id: String) throws {
        let card = try XCTUnwrap(URL(string: "privsong://play?song=" + id))
        // With a kind set the app starts signed out.
        app.launchEnvironment["PRIVSONG_TEST_KIND"] = nil
        app.open(card)
    }

    /// Started by a card after being gone for a while, the app has to read its library first.
    func testStartsWithTheSongOfACard() throws {
        try launch("fnos")
        signIn()
        // Hiss, whose ID is made from its name in tests/media-server/lib/catalog.mjs.
        try start(withSong: "237482993fb1e46d81e9903f8b6db744")
        let elapsed = app.staticTexts["elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 40), "The player opens")
        XCTAssertEqual(playingTitle, "Hiss")
        wait("the song plays") { !["0:00", "0:01"].contains(elapsed.label) }
    }

    func testSignsInToEmbyAndOpensAnAlbum() throws {
        try launch("emby")
        signIn()
        openLibrary("albums")
        let album = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Paper Planes")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 20))
        focus(album)
        remote.press(.select)
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 15), "The album opens")
        keep("album")
        press(.left, until: { self.app.buttons["播放"].hasFocus || self.app.buttons["随机"].hasFocus })
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["elapsed"].waitForExistence(timeout: 20))
        wait("the album plays") { !["0:00", "0:01"].contains(self.app.staticTexts["elapsed"].label) }
    }

    func testSignsInToNeteaseAndPlays() throws {
        try launch("fnos")
        signIn()
        open("云音乐")
        XCTAssertTrue(app.images["云音乐登录二维码"].waitForExistence(timeout: 20), "A code to scan shows")
        keep("netease-sign-in")

        // The mock confirms the code by itself after a few checks.
        let daily = app.buttons["netease-daily"]
        XCTAssertTrue(daily.waitForExistence(timeout: 40), "The lists show once signed in")
        keep("netease")
        focus(daily)
        remote.press(.select)
        XCTAssertTrue(element(containing: "日出之前").waitForExistence(timeout: 15), "The whole list opens")
        keep("netease-daily")
        press(.left, until: { self.app.buttons["播放"].hasFocus || self.app.buttons["随机"].hasFocus || self.app.buttons["刷新"].hasFocus })
        focus(app.buttons["播放"])
        remote.press(.select)
        let elapsed = app.staticTexts["elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 20))
        wait("the NetEase song plays") { !["0:00", "0:01"].contains(elapsed.label) }
        XCTAssertTrue(app.buttons["第一句"].waitForExistence(timeout: 15), "Its lyrics show")
        keep("netease-player")
    }

    // MARK: Steps

    private let focused = NSPredicate(format: "hasFocus == true")

    private func signIn() {
        let connect = app.buttons["连接"]
        XCTAssertTrue(connect.waitForExistence(timeout: 40))
        keep("sign-in")
        press(.down, until: { connect.hasFocus })
        remote.press(.select)
        XCTAssertTrue(app.buttons["library-songs"].waitForExistence(timeout: 60), "The library shows")
        // It fades in over the sign-in page before it takes the focus, and until then the back button
        // leaves the app.
        wait("the library has the focus") {
            !self.app.secureTextFields.firstMatch.exists && self.app.descendants(matching: .any).matching(self.focused).firstMatch.exists
        }
    }

    /// tvOS 27 shows what's playing in a corner for some seconds, and while it does the back button goes to
    /// that first. It does so again for each song, and they are short here, so it may take more than a second press.
    private func closePlayer() {
        let elapsed = app.staticTexts["elapsed"]
        let isClosed = { !elapsed.exists || !elapsed.isHittable }
        for _ in 0..<4 {
            remote.press(.menu)
            let deadline = Date().addingTimeInterval(6)
            while !isClosed(), Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
            if isClosed() { return }
        }
        keep("failed")
        XCTFail("The player stays open")
    }

    /// In the order of the tab bar.
    private let tabs = ["正在播放", "首页", "发现", "云音乐", "设置"]

    private func openLibrary(_ page: String) {
        open("首页")
        focus(app.buttons["library-\(page)"])
        remote.press(.select)
    }

    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Moves toward the element from wherever the focus is.
    private func focus(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 20))
        /// What had the focus before the last move toward the element.
        var before: CGRect?
        for attempt in 0..<25 {
            if element.hasFocus { return }
            let holder = app.descendants(matching: .any).matching(focused).firstMatch
            guard holder.exists else {
                // tvOS sometimes doesn't say what it has moved the focus to until it moves again. One step on
                // from right beside the element that's where it is, and moving again would only lose it. Were
                // it not, what the test presses next wouldn't do what it waits for.
                if let before, isBeside(before, element.frame) { return }
                before = nil
                remote.press(attempt.isMultiple(of: 2) ? .right : .left)
                Thread.sleep(forTimeInterval: 0.5)
                continue
            }
            let (from, to) = (holder.frame, element.frame)
            let button: XCUIRemote.Button = to.minY >= from.maxY ? .down : to.maxY <= from.minY ? .up : to.midX > from.midX ? .right : .left
            before = from
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.5)
        }
        keep("failed")
        XCTAssertTrue(element.hasFocus, "Focus didn't get to \(element)")
    }

    /// Next to each other in a row or a column, with no room for anything between them.
    private func isBeside(_ a: CGRect, _ b: CGRect) -> Bool {
        let across = max(b.minX - a.maxX, a.minX - b.maxX)
        let down = max(b.minY - a.maxY, a.minY - b.maxY)
        return min(across, down) < 0 && max(across, down) < 100
    }

    private func open(_ tab: String) {
        let current = app.tabBars.buttons.matching(focused).firstMatch
        // On a slow machine a page that has just come up may take a moment to get the focus.
        _ = app.descendants(matching: .any).matching(focused).firstMatch.waitForExistence(timeout: 3)
        press(.menu, until: { current.exists }, most: 6)
        let target = tabs.firstIndex(of: tab)!
        for _ in 0..<10 {
            guard current.exists, let at = tabs.firstIndex(of: current.label), at != target else { break }
            remote.press(target > at ? .right : .left)
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertEqual(current.label, tab)
        remote.press(.select)
    }

    private func press(_ button: XCUIRemote.Button, until done: () -> Bool, most: Int = 15) {
        for _ in 0..<most {
            if done() { return }
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertTrue(done(), "Focus didn't get there")
    }

    private func wait(_ what: String, timeout: TimeInterval = 30, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                keep("failed")
                return XCTFail("Waited until \(what)")
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
