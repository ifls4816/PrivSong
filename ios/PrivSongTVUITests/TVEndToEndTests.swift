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
        app.launch()
    }

    func testBrowsesAndPlaysFromFnosMusic() throws {
        try launch("fnos")
        signInIfNeeded()
        keep("home")

        // Down from the tab bar to the first shelf, and play its first song.
        press(.down, until: { self.app.buttons.matching(self.focused).firstMatch.exists && !self.app.tabBars.buttons.matching(self.focused).firstMatch.exists })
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
        remote.press(.menu)
        wait("the player closes") { !elapsed.exists || !elapsed.isHittable }

        for (tab, content) in [("专辑", "晨光"), ("艺人", "林一"), ("歌单", "通勤"), ("歌曲", "随机播放"), ("设置", "断开连接")] {
            open(tab)
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", content)).firstMatch
                .waitForExistence(timeout: 15), "\(tab) shows \(content)")
            keep(tab)
        }
    }

    func testSignsInToEmbyAndOpensAnAlbum() throws {
        try launch("emby")
        signInIfNeeded()
        open("专辑")
        let album = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Paper Planes")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 20))
        press(.down, until: { !self.app.tabBars.buttons.matching(self.focused).firstMatch.exists })
        remote.press(.select)
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 15), "The album opens")
        keep("album")
        press(.left, until: { self.app.buttons["播放"].hasFocus || self.app.buttons["随机"].hasFocus })
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["elapsed"].waitForExistence(timeout: 20))
        wait("the album plays") { !["0:00", "0:01"].contains(self.app.staticTexts["elapsed"].label) }
    }

    // MARK: Steps

    private let focused = NSPredicate(format: "hasFocus == true")

    /// The simulator keeps the last test's account: signs out of it first.
    private func signInIfNeeded() {
        let connect = app.buttons["连接"]
        if !connect.waitForExistence(timeout: 20) {
            open("设置")
            let signOut = app.buttons["断开连接"]
            press(.down, until: { signOut.exists && signOut.hasFocus }, most: 40)
            remote.press(.select)
            let confirm = app.buttons.matching(identifier: "断开连接").element(boundBy: 1)
            XCTAssertTrue(confirm.waitForExistence(timeout: 10))
            press(.up, until: { confirm.hasFocus })
            remote.press(.select)
            XCTAssertTrue(connect.waitForExistence(timeout: 20))
        }
        keep("sign-in")
        press(.down, until: { connect.hasFocus })
        remote.press(.select)
        XCTAssertTrue(app.tabBars.buttons["首页"].waitForExistence(timeout: 30), "Signed in")
        XCTAssertTrue(app.staticTexts["每日推荐"].waitForExistence(timeout: 30), "The library shows")
    }

    private func open(_ tab: String) {
        let button = app.tabBars.buttons[tab]
        press(.menu, until: { self.app.tabBars.buttons.matching(self.focused).firstMatch.exists }, most: 6)
        let names = app.tabBars.buttons.allElementsBoundByIndex.map(\.label)
        for _ in 0..<12 where !button.hasFocus {
            let at = names.firstIndex { app.tabBars.buttons[$0].hasFocus } ?? 0
            remote.press((names.firstIndex(of: tab) ?? 0) > at ? .right : .left)
        }
        XCTAssertTrue(button.hasFocus, "\(tab) has the focus")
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
