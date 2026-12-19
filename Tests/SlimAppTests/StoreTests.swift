import XCTest
import SlimCore
@testable import SlimApp

@MainActor
final class StoreTests: XCTestCase {
    private func fixture() throws -> Report {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        addTeardownBlock { try FileManager.default.removeItem(at: home) }
        let dir = home.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["甲.txt", "乙.txt", "独立.txt", "模型.gguf"] {
            try Data((name == "独立.txt" ? "unique" : "same").utf8).write(to: dir.appending(path: name))
        }
        return try Scanner.scan(root: home, home: home)
    }

    func testSnapshotRejectsForeignGroupsSkipsAndIndexForSameRoot() throws {
        let home = try fixture().root
        let changed = home.appending(path: "Downloads/副本.txt")
        try Data("unique".utf8).write(to: changed)
        let old = try Scanner.scan(root: home, home: home)
        try FileManager.default.removeItem(at: changed)
        let checked = try Duplicates.check(in: old)
        XCTAssertEqual(checked.groups.count, 1)
        XCTAssertFalse(checked.skipped.isEmpty)
        let previous = Snapshot(old, checked)
        let current = try Scanner.scan(root: home, home: home)
        let snapshot = Snapshot(current, checked, reusing: previous)
        XCTAssertNil(snapshot.checked)
        XCTAssertEqual(snapshot.skipped, current.skipped)
        XCTAssertEqual(snapshot.skipCount, 0)
        XCTAssertNil(snapshot.index.byPath[changed.path])
        XCTAssertTrue(snapshot.index.groupNumber.isEmpty)
        XCTAssertTrue(snapshot.index.results(Query(category: .duplicates)).isEmpty)
        let id = try XCTUnwrap(checked.groups.first?.first)
        XCTAssertFalse(snapshot.review.canSelect(id, selected: []))
    }

    func testSelectionAndHistory() async throws {
        let report = try fixture()
        let store = Store()
        await store.load(report: report)
        XCTAssertTrue(store.selected.isEmpty)
        store.enter(try XCTUnwrap(store.results.first))
        await store.waitForFilter()
        XCTAssertEqual(store.results.count, 4)
        for item in store.results { store.toggle(item) }
        XCTAssertEqual(store.selection.map(\.name), ["独立.txt"])
        store.back()
        await store.waitForFilter()
        XCTAssertEqual(store.results.count, 1)
        XCTAssertEqual(store.selected.count, 1)
        store.scan(report.root)
        store.cancel()
        await Task.yield()
        XCTAssertTrue(store.selected.isEmpty)
        XCTAssertNil(store.snapshot)
        XCTAssertFalse(store.busy)
    }

    func testDuplicateStateAndSearch() async throws {
        let report = try fixture()
        let store = Store()
        await store.load(report: report, checked: try Duplicates.check(in: report))
        store.query.category = .duplicates
        await store.waitForFilter()
        XCTAssertEqual(store.results.count, 2)
        XCTAssertFalse(store.impact(try XCTUnwrap(store.results.first)).contains("唯一副本"))
        for item in store.results { store.toggle(item) }
        XCTAssertEqual(store.selected.count, 1)
        store.query.category = .files
        store.query.search = "甲"
        store.query.search = "乙"
        await store.waitForFilter()
        XCTAssertEqual(store.results.map(\.name), ["乙.txt"])
        await store.load(report: report)
        XCTAssertTrue(store.selected.isEmpty)
        XCTAssertEqual(store.query, Query())
    }

    private func settle(_ store: Store) async throws {
        for _ in 0..<200 where store.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.busy)
        await store.waitForFilter()
    }

    func testRecentDownloadsRemainLockedAndExplainRisks() async throws {
        let root = try fixture().root
        let downloads = root.appending(path: "Downloads", directoryHint: .isDirectory)
        let paths = ["models/file.incomplete", "app.dmg.crdownload", "video.PART", "clip.mp4.partial",
                     "movie.download/movie.mp4", "doc.download", "code.swift", "normal.pdf"]
        for (index, path) in paths.enumerated() {
            let file = downloads.appending(path: path, directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 65, count: 100 + index).write(to: file)
        }
        let store = Store()
        await store.load(report: try Scanner.scan(root: downloads, home: root))
        store.change(.recent)
        store.query.largeBytes = 1
        await store.waitForFilter()
        for path in paths {
            let item = try XCTUnwrap(store.results.first { $0.path == downloads.path + "/" + path })
            store.toggle(item)
            guard path != "normal.pdf" else { continue }
            XCTAssertFalse(item.canTrash, path)
            XCTAssertNotNil(store.restriction(item), path)
            if path != "code.swift" {
                XCTAssertTrue(item.explanation.contains("下载"), path)
                XCTAssertTrue(store.impact(item).contains("不要移动"), path)
            }
        }
        XCTAssertEqual(store.selection.map(\.name), ["normal.pdf"])
    }

    func testUnchangedQueryRefreshesForDifferentSnapshot() async throws {
        let store = Store()
        let first = try fixture()
        let next = try fixture()
        await store.load(report: first)
        await store.load(report: next)
        XCTAssertEqual(store.results.map(\.path), [next.root.path + "/Downloads"])
        let date = try XCTUnwrap(store.snapshot?.scannedAt)
        store.change(.duplicates)
        await store.waitForFilter()
        XCTAssertTrue(store.results.isEmpty)
        store.check()
        try await settle(store)
        XCTAssertEqual(store.results.count, 2)
        XCTAssertEqual(store.snapshot?.scannedAt, date)
    }

    func testSingleReviewIsIndependentOfBatchAndCancelsCleanly() async throws {
        let report = try fixture()
        let store = Store()
        await store.load(report: report, checked: try Duplicates.check(in: report))
        let a = try XCTUnwrap(report.entries.first { $0.name == "甲.txt" })
        let b = try XCTUnwrap(report.entries.first { $0.name == "独立.txt" })
        store.toggle(a)
        store.change(.files)
        store.query.search = "独立"
        await store.waitForFilter()
        store.preview = b.url
        store.reviewSingle(b)
        XCTAssertTrue(store.showReview)
        XCTAssertNil(store.preview)
        XCTAssertEqual(store.reviewEntries, [b])
        XCTAssertEqual(store.otherSelections, 1)
        store.reviewSelection()
        store.reviewSingle(a)
        store.toggle(a)
        store.clearSelection()
        XCTAssertEqual(store.reviewEntries, [b])
        XCTAssertEqual(store.selected, [a.id])
        store.cancelReview()
        XCTAssertFalse(store.showReview)
        XCTAssertEqual(store.reviewEntries, [])
        store.move()
        XCTAssertFalse(store.busy)
        store.reviewSingle(a)
        XCTAssertEqual(store.otherSelections, 0)
        XCTAssertEqual(store.reviewEntries, [a])
        store.cancelReview()
        store.reviewSelection()
        XCTAssertEqual(store.reviewEntries, [a])
        store.toggle(a)
        XCTAssertTrue(store.reviewEntries.isEmpty)
        store.move()
        XCTAssertFalse(store.busy)
    }

    func testQuestionContainsOnlyNearbyLocationAndNoFileContents() async throws {
        let home = try fixture().home
        let folder = home.appending(path: "Downloads/私人目录/导出")
        let url = folder.appending(path: "一份\n清单.unknown")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("private body".utf8).write(to: url)
        let report = try Scanner.scan(root: folder, home: home)
        let item = try XCTUnwrap(report.entries.first)
        let text = item.question(home: home, restriction: item.reason)
        XCTAssertTrue(text.contains("导出/一份\\n清单.unknown"))
        XCTAssertFalse(text.contains(home.path))
        XCTAssertFalse(text.contains("私人目录"))
        XCTAssertFalse(text.contains("private body"))
        XCTAssertFalse(item.question(home: folder, restriction: item.reason).contains("导出/"))
    }

    func testSingleReviewRejectsLockedStaleAndLastCopy() async throws {
        let report = try fixture()
        let store = Store()
        await store.load(report: report)
        let a = try XCTUnwrap(report.entries.first { $0.name == "甲.txt" })
        let b = try XCTUnwrap(report.entries.first { $0.name == "乙.txt" })
        let model = try XCTUnwrap(report.entries.first { $0.name == "模型.gguf" })
        let unique = try XCTUnwrap(report.entries.first { $0.name == "独立.txt" })
        for item in [a, model] {
            store.reviewSingle(item)
            XCTAssertFalse(store.showReview)
        }
        await store.load(report: report, checked: try Duplicates.check(in: report))
        store.toggle(a)
        store.reviewSingle(b)
        XCTAssertFalse(store.showReview)
        store.reviewSingle(a)
        XCTAssertEqual(store.reviewEntries, [a])
        store.cancelReview()
        try Data("new contents".utf8).write(to: unique.url, options: .atomic)
        await store.load(report: try Scanner.scan(root: report.root, home: report.home))
        store.reviewSingle(unique)
        XCTAssertFalse(store.showReview)
        store.reviewSelection()
        XCTAssertFalse(store.showReview)
    }

    func testSingleMoveRevalidatesOnlyTheReviewedFile() async throws {
        let report = try fixture()
        let store = Store()
        await store.load(report: report, checked: try Duplicates.check(in: report))
        let a = try XCTUnwrap(report.entries.first { $0.name == "甲.txt" })
        let b = try XCTUnwrap(report.entries.first { $0.name == "独立.txt" })
        store.toggle(a)
        store.reviewSingle(b)
        // Both have changed, so even a regression in scope cannot reach the real Trash.
        for file in [a, b] { try Data("changed".utf8).write(to: file.url) }
        store.move()
        store.cancelReview()
        store.move()
        XCTAssertTrue(store.moving)
        try await settle(store)
        XCTAssertEqual(store.outcomes.map(\.id), [b.id])
        XCTAssertEqual(store.outcomes.map(\.moved), [false])
        XCTAssertTrue(store.showReceipt)
        XCTAssertTrue(store.reviewEntries.isEmpty)
        XCTAssertTrue(store.selected.isEmpty)
        XCTAssertNil(store.snapshot)
        XCTAssertEqual(try Data(contentsOf: a.url), Data("changed".utf8))
        XCTAssertEqual(try Data(contentsOf: b.url), Data("changed".utf8))
    }

    func testFailedMoveDoesNotLeaveStaleActions() async throws {
        let report = try fixture()
        let item = try XCTUnwrap(report.entries.first { $0.name == "独立.txt" })
        let store = Store()
        await store.load(report: report)
        store.toggle(item)
        store.move()
        XCTAssertFalse(store.moving, "未复核时不能移走文件")
        store.reviewSelection()
        store.scan(report.root)
        XCTAssertFalse(store.busy, "复核期间不得切换扫描")
        store.toggle(item)
        XCTAssertTrue(store.selected.isEmpty)
        store.cancelReview()
        store.toggle(item)
        store.reviewSelection()
        try Data("changed sample".utf8).write(to: item.url)
        store.move()
        XCTAssertTrue(store.moving)
        store.scan(report.root)
        XCTAssertTrue(store.moving)
        try await settle(store)
        XCTAssertNil(store.snapshot)
        XCTAssertEqual(store.selectedBytes, 0)
        XCTAssertTrue(store.selected.isEmpty)
        XCTAssertTrue(store.showReceipt)
        let outcome = try XCTUnwrap(store.outcomes.first)
        XCTAssertEqual(outcome.id, item.id)
        XCTAssertFalse(outcome.moved)
        XCTAssertNotNil(outcome.reason)
        XCTAssertEqual(try Data(contentsOf: item.url), Data("changed sample".utf8))
    }

    func testCheckCancellationAndRescan() async throws {
        let report = try fixture()
        let store = Store()
        await store.load(report: report)
        store.check()
        store.cancel()
        XCTAssertNil(store.snapshot?.checked)
        XCTAssertNotNil(store.message)
        store.check()
        try await settle(store)
        XCTAssertEqual(store.query.category, .duplicates)
        XCTAssertEqual(store.results.count, 2)
        store.scan(report.root.appending(path: "不存在"), keepPrevious: true)
        try await settle(store)
        XCTAssertNil(store.snapshot)
        XCTAssertNotNil(store.message)
        store.back()
        await store.waitForFilter()
        XCTAssertEqual(store.results.count, 2)
        XCTAssertEqual(store.selected.count, 0)
        store.scan(report.root)
        store.cancel()
        store.scan(report.root.appending(path: "Downloads"))
        try await settle(store)
        XCTAssertEqual(store.snapshot?.report.root.lastPathComponent, "Downloads")
        XCTAssertTrue(store.results.allSatisfy { !$0.canTrash })
    }

    func testChangingFocusClosesPreviousPreview() async throws {
        let report = try fixture()
        let store = Store()
        await store.load(report: report)
        let item = try XCTUnwrap(report.entries.first { $0.name == "独立.txt" })
        store.focused = item.id
        store.preview = item.url
        store.focused = nil
        XCTAssertNil(store.preview)
    }
}

extension StoreTests {
    func testCheckedItemsAreLiveAndReviewIncludesHiddenSelections() async throws {
        let report = try fixture()
        let store = Store()
        await store.load(report: report, checked: try Duplicates.check(in: report))
        let a = try XCTUnwrap(report.entries.first { $0.name == "甲.txt" })
        let b = try XCTUnwrap(report.entries.first { $0.name == "独立.txt" })
        store.toggle(a)
        store.change(.files)
        store.toggle(b)
        store.change(.selected)
        await store.waitForFilter()
        XCTAssertEqual(Set(store.results), [a, b])
        store.query.search = "独立"
        await store.waitForFilter()
        XCTAssertEqual(store.results, [b])
        store.focused = b.id
        store.reviewSelection()
        XCTAssertEqual(Set(store.reviewEntries), [a, b])
        store.toggle(b)
        store.cancelReview()
        XCTAssertNil(store.focused)
        XCTAssertTrue(store.results.isEmpty)
        XCTAssertEqual(store.selectedBytes, a.allocatedBytes)
        store.query.resetFilters()
        await store.waitForFilter()
        XCTAssertEqual(store.results, [a])
        store.query.search = "甲"
        store.clearSelection()
        await store.waitForFilter()
        XCTAssertTrue(store.results.isEmpty)
        XCTAssertEqual(store.selectedBytes, 0)
    }

    func testChangingScopeRequiresAcknowledgementWhenSelectionExists() async throws {
        let report = try fixture()
        let store = Store()
        await store.load(report: report)
        let entry = try XCTUnwrap(report.entries.first { $0.name == "独立.txt" })
        store.toggle(entry)
        store.choosingLocation = true
        store.requestScan(report.root)
        XCTAssertNotNil(store.pendingNavigation)
        XCTAssertFalse(store.busy)
        store.pendingNavigation = nil
        XCTAssertEqual(store.selection, [entry])
        store.requestScan(report.root, keepPrevious: true)
        let pending = try XCTUnwrap(store.pendingNavigation)
        store.confirm(pending)
        XCTAssertNil(store.pendingNavigation)
        XCTAssertFalse(store.choosingLocation)
        XCTAssertTrue(store.selected.isEmpty)
        store.cancel()
        store.back()
        await store.waitForFilter()
        XCTAssertEqual(store.snapshot?.report.root, report.root)
    }

    func testSortSurvivesFolderNavigationAndSelection() async throws {
        let store = Store()
        await store.load(report: try fixture())
        store.query.sort = .name
        await store.waitForFilter()
        let folder = try XCTUnwrap(store.results.first)
        store.enter(folder)
        await store.waitForFilter()
        XCTAssertEqual(store.query.sort, .name)
        let entry = try XCTUnwrap(store.results.first { $0.name == "独立.txt" })
        store.toggle(entry)
        store.query.sort = .oldest
        await store.waitForFilter()
        XCTAssertEqual(store.directoryLeaders, store.snapshot?.index.largestChildren(of: folder.path))
        store.query.search = "独立"
        await store.waitForFilter()
        XCTAssertEqual(store.results.count, 1)
        XCTAssertEqual(store.directoryLeaders.count, 4)
        store.back()
        await store.waitForFilter()
        XCTAssertEqual(store.query.sort, .name)
        XCTAssertNil(store.query.directory)
        XCTAssertEqual(store.selection, [entry])
    }
}

extension StoreTests {
    func testSelectionChartReplacesRemovedLeaderAndIgnoresFilters() async throws {
        let home = try fixture().home
        for i in 1...6 {
            let url = home.appending(path: "Downloads/archive-\(i).zip")
            try Data(repeating: UInt8(i), count: i * 65_536).write(to: url)
        }
        let store = Store()
        await store.load(report: try Scanner.scan(root: home, home: home))
        store.change(.packages)
        await store.waitForFilter()
        let entries = store.results
        XCTAssertEqual(entries.count, 6)
        for item in entries.reversed() { store.toggle(item) }
        XCTAssertEqual(store.selectionLeaders, Array(entries.prefix(4)))
        store.change(.selected)
        store.query.filterAge = true
        await store.waitForFilter()
        XCTAssertTrue(store.results.isEmpty)
        XCTAssertEqual(store.selectionLeaders, Array(entries.prefix(4)))
        store.reviewSelection()
        XCTAssertEqual(store.reviewEntries.count, 6)
        store.toggle(try XCTUnwrap(entries.first))
        XCTAssertEqual(store.selectionLeaders, Array(entries.dropFirst().prefix(4)))
        store.cancelReview()
        store.clearSelection()
        XCTAssertTrue(store.selectionLeaders.isEmpty)
    }
}
