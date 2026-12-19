import XCTest
@testable import SlimCore

final class QueryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func entry(_ path: String, bytes: Int64 = 0, days: Int = 0,
                       kind: Kind = .ordinary, directory: Bool = false, logical: Int64? = nil) -> Entry {
        Entry(path: path, identity: FileID(stat()), isDirectory: directory,
              logicalBytes: logical ?? bytes, allocatedBytes: bytes, modified: now.addingTimeInterval(-Double(days * 86400)),
              kind: kind, canTrash: false, reason: "", impact: "")
    }

    func testRecentUsesAllocatedBytesAndSnapshotTime() {
        let today = entry("/root/clip.mov", bytes: 100_000_000)
        let boundary = entry("/root/models/part.incomplete", bytes: 200_000_000, days: 1, kind: .model)
        let index = QueryIndex(root: "/root", entries: [
            today, boundary, entry("/root/dir", bytes: 300_000_000, directory: true),
            entry("/root/sparse", bytes: 99_999_999, logical: 2_000_000_000),
            entry("/root/future", bytes: 500_000_000, days: -1),
            entry("/root/past", bytes: 500_000_000, days: 2)
        ])
        var q = Query()
        q.category = .recent
        XCTAssertEqual(q.recentDays, 1)
        XCTAssertEqual(index.results(q, now: now), [boundary, today])
        XCTAssertEqual(index.results(q, now: now.addingTimeInterval(1)), [today])
        XCTAssertEqual(index.results(q, now: now.addingTimeInterval(-1)), [boundary])
        XCTAssertTrue(index.results(q, now: now, cancelled: { true }).isEmpty)
    }

    func testRecentScopeSizeAndSearch() {
        let week = entry("/root/a/图.JPG", bytes: 120_000_000, days: 7, kind: .protected)
        let month = entry("/root/a/src/图.jpg", bytes: 500_000_000, days: 30, kind: .project)
        let index = QueryIndex(root: "/root", entries: [
            week, month, entry("/root/a/其他", bytes: 500_000_000),
            entry("/root/a2/图.jpg", bytes: 500_000_000), entry("/root/a/旧图.jpg", bytes: 500_000_000, days: 31)
        ])
        var q = Query()
        q.category = .recent
        q.search = " jpg "
        q.directory = "/root/a"
        q.recentDays = 7
        XCTAssertEqual(index.results(q, now: now), [week])
        q.recentDays = 30
        XCTAssertEqual(index.results(q, now: now), [month, week])
        q.largeBytes = 500_000_000
        XCTAssertEqual(index.results(q, now: now), [month])
    }

    func testFilters() {
        let bundle = entry("/个人/下载/副本.ZIP", bytes: 50, days: 120, kind: .archive)
        let model = entry("/个人/模型.gguf", bytes: 80, kind: .model)
        let dir = entry("/个人/下载", bytes: 50, directory: true)
        let other = entry("/个人/下载2/副本.zip", bytes: 20, kind: .archive)
        let index = QueryIndex(root: "/个人", entries: [dir, bundle, model, other])
        var q = Query()
        XCTAssertEqual(index.results(q), [model, dir])
        q.directory = dir.path
        XCTAssertEqual(index.results(q), [bundle])
        q.search = "zip"
        XCTAssertEqual(index.results(q), [bundle])
        q = Query()
        q.category = .packages
        XCTAssertEqual(index.results(q), [bundle, other])
        q.search = "下载2"
        XCTAssertEqual(index.results(q), [other])
        q.search = ""
        q.filterAge = true
        XCTAssertEqual(index.results(q, now: now), [bundle])
        q.filterSize = true
        XCTAssertEqual(index.results(q, now: now), [])
        q = Query()
        q.category = .models
        XCTAssertEqual(index.results(q), [model])
    }

    func testRootSeparator() {
        let item = entry("/Users", directory: true)
        XCTAssertEqual(QueryIndex(root: "/", entries: [item]).results(Query()), [item])
    }

    func testThresholds() {
        var q = Query()
        XCTAssertEqual(Query().minimumAgeDays, 90)
        XCTAssertEqual(Query().largeBytes, 100_000_000)
        let a = entry("/test/a", bytes: 100_000_000, days: 90)
        let b = entry("/test/b", bytes: 99_999_999, days: 89)
        let index = QueryIndex(root: "/test", entries: [b,a])
        q.category = .large
        XCTAssertEqual(index.results(q), [a])
        q.category = .old
        XCTAssertEqual(index.results(q, now: now), [a])
        q.minimumAgeDays = 30
        XCTAssertEqual(index.results(q, now: now), [a,b])
    }

    func testDistinctPaths() {
        let a = entry("/test/a/图.png", bytes: 12)
        let b = entry("/test/b/图.png", bytes: 1)
        let index = QueryIndex(root: "/test", entries: [b,a], groups: [[b.path, a.path]])
        var q = Query()
        q.search = "图"
        XCTAssertEqual(index.results(q), [a,b])
        q.category = .duplicates
        XCTAssertEqual(index.results(q), [b,a])
    }
}

extension QueryTests {
    func testBreakdownUsesOnlyImmediateChildrenAndRespectsPathBoundaries() {
        let parent = entry("/root/foo", bytes: 20, directory: true)
        let child = entry("/root/foo/file", bytes: 17)
        let accent = entry("/root/foo/\u{301}note", bytes: 3)
        let neighbor = entry("/root/foobar", bytes: 11, directory: true)
        let index = QueryIndex(root: "/root", entries: [parent, neighbor, child, accent])
        XCTAssertEqual(index.largestChildren(of: "/root"), [parent, neighbor])
        XCTAssertEqual(index.largestChildren(of: parent.path), [child, accent])
        XCTAssertEqual(index.largestChildren(of: parent.path, limit: 1), [child])
        XCTAssertTrue(index.largestChildren(of: parent.path, limit: 0).isEmpty)
        var q = Query()
        q.directory = parent.path
        XCTAssertEqual(index.results(q), [child, accent])
    }

    func testSortingIsStableAndPreservesDuplicateGroups() {
        let a = entry("/root/a/clip10.mov", bytes: 8, days: 3)
        let b = entry("/root/b/clip2.mov", bytes: 5, days: 1)
        let c = entry("/root/c/clip2.mov", bytes: 9, days: 1)
        let d = entry("/root/d/clip3.mov", bytes: 8, days: 2)
        let index = QueryIndex(root: "/root", entries: [d, c, a, b],
                               groups: [[a.id, d.id], [c.id, b.id]])
        var q = Query(category: .files)
        XCTAssertEqual(index.results(q), [c, a, d, b])
        q.sort = .name
        XCTAssertEqual(index.results(q), [c, b, d, a])
        q.sort = .oldest
        XCTAssertEqual(index.results(q), [a, d, c, b])
        q.sort = .newest
        XCTAssertEqual(index.results(q), [c, b, d, a])
        var count = 0
        XCTAssertTrue(index.results(q, cancelled: { count += 1; return count > 4 }).isEmpty)
        q.category = .duplicates
        XCTAssertEqual(index.results(q), [a, d, c, b])
    }

    func testSelectionUsesOnlyCurrentIndexAndAppliesFilters() {
        let a = entry("/r/foo", bytes: 30, directory: true)
        let b = entry("/r/bar.zip", bytes: 100)
        let c = entry("/r/foo/note.txt", bytes: 12)
        let index = QueryIndex(root: "/r", entries: [a, b, c])
        let selection: Set = [a.id, c.id, "/stale"]
        var query = Query(category: .selected)
        XCTAssertTrue(index.results(query).isEmpty)
        XCTAssertEqual(index.results(query, selected: selection), [a, c])
        query.search = "NOTE"
        XCTAssertEqual(index.results(query, selected: selection), [c])
        query.filterSize = true
        query.largeBytes = 20
        XCTAssertTrue(index.results(query, selected: selection).isEmpty)
    }

    func testResetRetainsLocationAndSortAndRestoresDefaultThresholds() {
        var q = Query(category: .recent)
        q.directory = "/r/folder"
        q.sort = .oldest
        XCTAssertFalse(q.hasCustomFilters)
        q.recentDays = 7
        XCTAssertTrue(q.hasCustomFilters)
        q.largeBytes = 1
        q.search = "x"
        q.resetFilters()
        XCTAssertEqual(q.category, .recent)
        XCTAssertEqual(q.directory, "/r/folder")
        XCTAssertEqual(q.sort, .oldest)
        XCTAssertFalse(q.hasCustomFilters)
        XCTAssertEqual(q.recentDays, 1)
        XCTAssertEqual(q.largeBytes, 100_000_000)
        q = Query(category: .old)
        q.minimumAgeDays = 365
        XCTAssertTrue(q.hasCustomFilters)
        q.resetFilters()
        XCTAssertFalse(q.hasCustomFilters)
    }
}
