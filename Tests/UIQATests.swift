import XCTest

@MainActor
final class HongguoQATests: XCTestCase {
    private func picture(_ app: XCUIApplication, playing: Bool) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND value == %@", "视频画面", playing ? "播放中" : "已暂停")).firstMatch
    }

    /// Explicit anonymous real playback; run only on a task simulator.
    func testV5PlaybackAndEpisodeSwitching() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.ooiua.hongguo.ios")
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO"]
        app.launch()
        if app.buttons["开始发现好故事"].waitForExistence(timeout: 5) { app.buttons["开始发现好故事"].tap() }
        XCTAssertTrue(app.tabBars.buttons["发现"].waitForExistence(timeout: 15))
        app.tabBars.buttons["发现"].tap()
        XCTAssertTrue(app.buttons["搜索短剧"].waitForExistence(timeout: 15))
        app.buttons["搜索短剧"].tap()
        let input = app.textFields["搜索剧名或关键词"]
        XCTAssertTrue(input.waitForExistence(timeout: 10)); input.tap(); input.typeText("无限白粥")
        app.buttons["搜索"].firstMatch.tap()
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "查看选集")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 40)); result.tap()
        let play = app.buttons["播放第 1 集"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 30)); play.tap()
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 60))
        capture("v5-first-episode")
        picture(app, playing: true).tap()
        XCTAssertTrue(picture(app, playing: false).waitForExistence(timeout: 5))
        picture(app, playing: false).tap()
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 10))
        app.buttons["视频画面"].swipeUp()
        let second = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "第 2 集")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 60))
        capture("v5-second-episode")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["player.brightness"].waitForExistence(timeout: 8))
        let video = app.buttons["视频画面"]
        func swipe(at x: CGFloat, from y: CGFloat, to target: CGFloat) {
            video.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
                .press(forDuration: 0.05, thenDragTo: video.coordinate(withNormalizedOffset: CGVector(dx: x, dy: target)))
        }
        func hasLandscapeEpisode(_ number: Int) -> Bool {
            app.buttons.matching(NSPredicate(format: "identifier == %@ AND label ENDSWITH %@", "player.dramaTitle", "，第 \(number) 集")).firstMatch.waitForExistence(timeout: 5)
        }
        swipe(at: 0.25, from: 0.34, to: 0.67)
        XCTAssertTrue(hasLandscapeEpisode(1))
        swipe(at: 0.72, from: 0.67, to: 0.34)
        XCTAssertTrue(hasLandscapeEpisode(2))
        XCUIDevice.shared.orientation = .portrait
        app.buttons["关闭播放器"].tap()
    }

    /// Anonymous live catalogue only, using a task-specific simulator with no personal account.
    func testHomeSectionsDoNotRepeat() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.ooiua.hongguo.ios")
        func ids(_ prefix: String) -> Set<String> {
            Set(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
                .allElementsBoundByIndex.map { String($0.identifier.dropFirst(prefix.count)) })
        }
        for (theme, prefix) in [("warm", "home.featured."), ("cards", "home.ranking.")] {
            app.launchArguments = ["-theme", theme, "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO"]
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch.waitForExistence(timeout: 60))
            let featuredIDs = ids(prefix)
            XCTAssertFalse(featuredIDs.isEmpty)
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.grid.")).firstMatch.waitForExistence(timeout: 15))
            XCTAssertTrue(featuredIDs.intersection(ids("home.grid.")).isEmpty, "Featured recommendations must not repeat in the poster grid")
            capture("home-\(theme)-unique-sections")
            app.terminate()
        }
    }

    func testUpdateSourcesAndVersion() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.ooiua.hongguo.ios")
        app.launch()
        if app.buttons["开始发现好故事"].waitForExistence(timeout: 10) { app.buttons["开始发现好故事"].tap() }
        XCTAssertTrue(app.tabBars.buttons["我的"].waitForExistence(timeout: 10))
        app.tabBars.buttons["我的"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "下载新版本与全能签在线源")).firstMatch.tap()
        XCTAssertTrue(app.buttons["updates.check"].waitForExistence(timeout: 5))
        capture("16a-update-version")
        XCTAssertNotNil(app.debugDescription.range(of: #"\d+\.\d+\.\d+\s*[（(]\d+[）)]"#, options: .regularExpression))
        XCTAssertFalse(app.buttons["updates.export"].exists)
        app.buttons["updates.route"].tap()
        app.buttons["官方 GitHub"].tap()
        for (identifier, title) in [("github", "官方 GitHub"), ("gh-proxy", "gh-proxy"), ("ghfast", "ghfast")] {
            let copy = app.buttons["updates.copy.\(identifier)"]
            if !copy.isHittable { app.swipeUp() }
            XCTAssertTrue(copy.waitForExistence(timeout: 5)); copy.tap()
            XCTAssertTrue(app.alerts["软件源"].waitForExistence(timeout: 3))
            XCTAssertTrue(app.alerts.staticTexts["已复制\(title)软件源地址，可在全能签中手动添加。"].exists)
            app.alerts.buttons["好"].tap()
        }
        capture("16-update-sources")
    }

    func testRealNavigationAndPlayback() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.ooiua.hongguo.ios")
        app.launch()
        if app.buttons["开始发现好故事"].waitForExistence(timeout: 10) {
            capture("01-theme-welcome"); app.buttons["开始发现好故事"].tap()
        }
        XCTAssertTrue(app.tabBars.buttons["首页"].waitForExistence(timeout: 10))
        capture("02-home")
        app.tabBars.buttons["片单"].tap()
        XCTAssertTrue(app.staticTexts["把喜欢的故事留在这里"].waitForExistence(timeout: 5))
        capture("03-library-empty")
        app.tabBars.buttons["我的"].tap(); capture("04-my")
        app.buttons["my.settings"].tap()
        app.staticTexts["主题样式"].tap(); capture("05-theme-settings")
        app.staticTexts["沉浸暗场"].tap()
        app.tabBars.buttons["首页"].tap()
        XCTAssertTrue(app.buttons["立即播放"].firstMatch.waitForExistence(timeout: 35))
        capture("06-immersive-home")
        app.tabBars.buttons["发现"].tap()
        XCTAssertTrue(app.buttons["搜索短剧"].waitForExistence(timeout: 10))
        capture("07-discover")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "筛选条件")).firstMatch.tap()
        capture("07b-filters"); app.buttons["查看结果"].tap()
        app.buttons["搜索短剧"].tap()
        let input = app.textFields["搜索剧名或关键词"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(); input.typeText("王妈"); app.buttons["搜索"].firstMatch.tap()
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "查看选集")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 40))
        capture("08-search-results"); result.tap()
        XCTAssertTrue(app.navigationBars["剧集详情"].waitForExistence(timeout: 10))
        let play = app.buttons["播放第 1 集"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 30))
        capture("09-detail")
        if app.buttons["detail.favorite"].exists { app.buttons["detail.favorite"].tap() }
        play.tap()
        XCTAssertTrue(app.buttons["关闭播放器"].waitForExistence(timeout: 10))
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 90))
        capture("10-player-live")
        app.buttons["player.speed"].tap()
        XCTAssertTrue(app.navigationBars["播放倍速"].waitForExistence(timeout: 5))
        capture("11-speed-picker")
        app.buttons["1.5×"].tap()
        XCTAssertTrue(app.buttons["player.speed"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["player.speed"].value as? String, "1.5×")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.45)).press(forDuration: 0.7)
        XCTAssertEqual(app.buttons["player.speed"].value as? String, "1.5×")
        app.buttons["视频画面"].swipeUp()
        let second = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "第 2 集")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 90))
        capture("12-player-next")
        app.buttons["视频画面"].swipeDown()
        let first = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "第 1 集")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 90))
        capture("12a-drag-previous")
        app.buttons["player.episodes"].tap()
        XCTAssertTrue(app.buttons["3"].waitForExistence(timeout: 5))
        capture("12b-episode-picker"); app.buttons["3"].tap()
        let third = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "第 3 集")).firstMatch
        XCTAssertTrue(third.waitForExistence(timeout: 10))
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 90))
        capture("12c-third-episode")
        app.buttons["关闭播放器"].tap()
        app.tabBars.buttons["片单"].tap()
        let resume = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续观看")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        capture("13-library-history")
        app.tabBars.buttons["我的"].tap()
        XCTAssertTrue(app.staticTexts["内容卡片"].waitForExistence(timeout: 5))
        app.staticTexts["内容卡片"].tap(); app.tabBars.buttons["首页"].tap()
        capture("14-cards-home")
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["片单"].waitForExistence(timeout: 10))
        app.tabBars.buttons["片单"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "第 3 集")).firstMatch.waitForExistence(timeout: 10))
        capture("15-library-after-relaunch")
    }

    /// Needs 有间客栈 in the local watch history and a live network.
    func testPlayerTapGestures() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.ooiua.hongguo.ios")
        app.launch()
        app.tabBars.buttons["片单"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "有间客栈")).firstMatch.tap()
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 90))
        let video = app.buttons["视频画面"]
        func point(_ x: CGFloat) -> XCUICoordinate { video.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)) }
        let progress = app.descendants(matching: .any).matching(identifier: "播放进度").firstMatch
        func percent() -> Double { Double((progress.value as? String ?? "0").filter { $0.isNumber || $0 == "." }) ?? 0 }
        point(0.5).tap()
        XCTAssertTrue(picture(app, playing: false).waitForExistence(timeout: 3), "portrait tap pauses")
        let start = percent()
        point(0.80).tap()
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 5), "portrait tap resumes")
        point(0.2).tap()
        XCTAssertTrue(picture(app, playing: false).waitForExistence(timeout: 5))
        // A sideways swipe without holding never seeks; holding first and then dragging does.
        point(0.2).press(forDuration: 0.05, thenDragTo: point(0.8)); sleep(1)
        XCTAssertLessThan(abs(percent() - start), 3, "a quick sideways swipe does not seek")
        point(0.2).press(forDuration: 0.8, thenDragTo: point(0.7)); sleep(1)
        capture("20-hold-drag-seek")
        XCTAssertGreaterThan(percent(), start + 5, "holding and dragging right moves ahead")
        point(0.5).tap()
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 5))
        app.buttons["player.dramaTitle"].tap()
        XCTAssertTrue(app.navigationBars["剧集详情"].waitForExistence(timeout: 5))
        capture("21-detail-over-player")
        app.buttons["完成"].tap()
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 5), "closing the detail page resumes playback")

        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let light = app.buttons["player.brightness"]
        XCTAssertTrue(light.waitForExistence(timeout: 8))
        point(0.5).doubleTap()
        XCTAssertTrue(picture(app, playing: false).waitForExistence(timeout: 4))
        let resume = app.buttons["player.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 3))
        resume.tap()
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 4), "one tap on the play icon resumes fullscreen playback")
        point(0.25).doubleTap()
        XCTAssertTrue(resume.waitForExistence(timeout: 4))
        point(0.25).tap()
        XCTAssertTrue(resume.waitForNonExistence(timeout: 3))
        XCTAssertTrue(picture(app, playing: false).exists)
        point(0.25).tap()
        XCTAssertTrue(light.waitForExistence(timeout: 3))
        let sound = app.buttons["player.volume"]
        let lock = app.buttons["player.touchLock"]
        XCTAssertLessThan(light.frame.midX, video.frame.midX)
        XCTAssertGreaterThan(sound.frame.midX, video.frame.midX)
        XCTAssertLessThan(lock.frame.midY, sound.frame.midY)
        XCTAssertEqual(lock.value as? String, "未锁定")
        lock.tap()
        let unlock = app.buttons["player.touchUnlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 3))
        XCTAssertEqual(unlock.value as? String, "已锁定")
        XCTAssertFalse(light.exists)
        unlock.tap()
        XCTAssertTrue(light.waitForExistence(timeout: 3))
        light.tap()
        let brightness = app.descendants(matching: .any).matching(identifier: "player.brightness.slider").firstMatch
        XCTAssertTrue(brightness.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(brightness.frame.height, brightness.frame.width * 2)
        XCTAssertLessThan(brightness.frame.midX, video.frame.midX)
        XCTAssertFalse(sound.exists)
        func level(_ control: XCUIElement) -> Double {
            Double((control.value as? String ?? "").filter { $0.isNumber }) ?? -1
        }
        let previous = level(brightness)
        XCTAssertTrue((0...100).contains(previous))
        let adjustedY = previous > 50 ? 0.75 : 0.25
        brightness.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo:
            brightness.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: adjustedY)))
        XCTAssertGreaterThan(abs(level(brightness) - previous), 10)
        brightness.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: CGFloat(1 - previous / 100))).tap()
        point(0.5).tap()
        sound.tap()
        let volume = app.descendants(matching: .any).matching(identifier: "player.volume.slider").firstMatch
        XCTAssertTrue(volume.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(volume.frame.midX, video.frame.midX)
        XCTAssertGreaterThan(volume.frame.height, volume.frame.width * 2)
        point(0.5).tap()
        point(0.25).doubleTap()
        XCTAssertTrue(picture(app, playing: true).waitForExistence(timeout: 4))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        let tree = XCTAttachment(string: XCUIApplication(bundleIdentifier: "com.ooiua.hongguo.ios").debugDescription)
        tree.name = name + "-accessibility"; tree.lifetime = .keepAlways; add(tree)
    }
}
