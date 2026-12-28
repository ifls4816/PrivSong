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
        signIn()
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
        signIn()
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

    private func signIn() {
        let connect = app.buttons["连接"]
        XCTAssertTrue(connect.waitForExistence(timeout: 40))
        keep("sign-in")
        press(.down, until: { connect.hasFocus })
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["每日推荐"].waitForExistence(timeout: 60), "The library shows")
    }

    /// In the order of the tab bar, which shows only as many as fit.
    private let tabs = ["正在播放", "首页", "歌曲", "专辑", "艺人", "歌单", "有声书", "搜索", "设置"]

    private func open(_ tab: String) {
        let current = app.tabBars.buttons.matching(focused).firstMatch
        press(.menu, until: { current.exists }, most: 6)
        let target = tabs.firstIndex(of: tab)!
        for _ in 0..<16 {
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
