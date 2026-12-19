import Darwin
import Foundation
import XCTest
@testable import SlimCore

final class ReviewTests: XCTestCase {
    private let fm = FileManager.default
    private let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "Slim-\(UUID())", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: home)
    }

    @discardableResult
    private func put(_ name: String, _ data: Data = Data([42])) throws -> URL {
        let url = home.appending(path: name, directoryHint: .notDirectory)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func scan() throws -> Report { try Scanner.scan(root: home, home: home) }

    private func assertBlocked(_ review: Review, _ ids: Set<String>,
                               file: StaticString = #filePath, line: UInt = #line) {
        var moved = [URL]()
        let results = review.move(ids, trash: { url in
            moved.append(url)
            return nil
        })
        XCTAssertTrue(moved.isEmpty, file: file, line: line)
        XCTAssertEqual(Set(results.map(\.id)), ids, file: file, line: line)
        XCTAssertTrue(results.allSatisfy { !$0.moved && $0.trashURL == nil && $0.reason?.isEmpty == false },
                      file: file, line: line)
    }

    func testExactCopies() throws {
        let data = Data(repeating: 5, count: 2_097_153)
        let first = try put("Downloads/a.txt", data).path
        let last = try put("Movies/b.mov", data).path
        let third = try put("Desktop/c.zip", data).path
        let different = try put("Downloads/d.dmg", data.dropLast() + Data([6])).path
        let model = try put("Downloads/model.gguf", data).path
        let report = try scan()
        let groups = try Duplicates.groups(in: report)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(try XCTUnwrap(groups.first)), [first, last, third])
        let review = Review(report: report, checked: try Duplicates.check(in: report))
        let others: Set = [first, third]
        XCTAssertFalse(review.canSelect(last, selected: others))
        XCTAssertTrue(review.canSelect(different, selected: others))
        XCTAssertTrue(review.canSelect(third, selected: [first]))
        XCTAssertFalse(review.canSelect(model, selected: []))
        assertBlocked(review, [first, last, third, model, home.path + "/unknown"])
    }

    func testUncheckedAndStaleChecks() throws {
        let a = try put("Downloads/a.txt").path
        let b = try put("Downloads/b.txt", Data([3])).path
        let old = try Duplicates.check(in: scan())
        XCTAssertFalse(Review(report: try scan(), checked: old).canSelect(a, selected: []))
        let c = try put("Downloads/c.txt").path
        let unique = try put("Documents/single.pdf", Data([1, 2])).path
        let report = try scan()
        for review in [Review(report: report), Review(report: report, checked: old)] {
            XCTAssertFalse(review.canSelect(c, selected: [a]))
            XCTAssertTrue(review.canSelect(unique, selected: []))
            assertBlocked(review, [a, b, c])
        }
    }

    func testKeeperLost() throws {
        let file = try put("Downloads/test.txt")
        let keeper = try put("Desktop/test.txt")
        let report = try scan()
        let review = Review(report: report, checked: try Duplicates.check(in: report))
        XCTAssertTrue(review.canSelect(file.path, selected: []))
        try fm.removeItem(at: keeper)
        assertBlocked(review, [file.path])
        try Data([42]).write(to: keeper)
        assertBlocked(review, [file.path])
    }

    func testMissingFirstKeeperFallsBackToVerifiedSecondCopy() throws {
        for i in 0..<3 { try put("Downloads/\(i).txt") }
        let report = try scan()
        let checked = try Duplicates.check(in: report)
        let group = try XCTUnwrap(checked.groups.first)
        XCTAssertEqual(group.count, 3)
        guard group.count == 3 else { return }
        try fm.removeItem(atPath: group[0])
        let destination = home.appending(path: "moved.txt")
        let results = Review(report: report, checked: checked).move([group[2]], trash: { source in
            try self.fm.moveItem(at: source, to: destination)
            return destination
        })
        XCTAssertEqual(results.map(\.moved), [true])
        XCTAssertFalse(fm.fileExists(atPath: group[2]))
        XCTAssertEqual(try Data(contentsOf: destination), Data([42]))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: group[1])), Data([42]))
    }

    func testRecheckKeeperBeforeEachMove() throws {
        let keeper = try put("Downloads/keeper.pdf")
        let ids = try Set(["Downloads/a.txt", "Movies/b.mp4"].map { try put($0).path })
        let report = try scan()
        let review = Review(report: report, checked: try Duplicates.check(in: report))
        let results = review.move(ids, trash: { source in
            let destination = self.home.appending(path: source.lastPathComponent)
            try self.fm.moveItem(at: source, to: destination)
            try self.fm.removeItem(at: keeper)
            return destination
        })
        XCTAssertEqual(results.map(\.moved), [true, false])
        XCTAssertEqual(ids.filter(fm.fileExists(atPath:)).count, 1)
    }

    func testReplacedParent() throws {
        let original = try put("Downloads/container/demo.pdf")
        let report = try scan()
        let parent = original.deletingLastPathComponent()
        let replacement = home.appending(path: "other")
        try fm.moveItem(at: parent, to: replacement)
        try fm.createSymbolicLink(at: parent, withDestinationURL: replacement)
        assertBlocked(Review(report: report), [original.path])
    }

    func testReplacedFile() throws {
        let original = try put("Downloads/demo.pdf")
        let report = try scan()
        try Data([42]).write(to: original, options: .atomic)
        assertBlocked(Review(report: report), [original.path])
    }

    func testChangedCache() throws {
        let dir = "Library/Developer/Xcode/DerivedData/Demo-123/Build/Intermediates.noindex"
        try put(dir + "/child/a.o")
        let cache = home.path + "/" + dir
        let review = Review(report: try scan())
        XCTAssertTrue(review.canSelect(cache, selected: []))
        try put(dir + "/child/b.o")
        assertBlocked(review, [cache])
    }

    func testTrashFailure() throws {
        let file = try put("Downloads/test.txt")
        let review = Review(report: try scan())
        let results = review.move([file.path], trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertEqual(results.first?.id, file.path)
        XCTAssertEqual(results.first?.moved, false)
        XCTAssertNil(results.first?.trashURL)
        XCTAssertFalse(try XCTUnwrap(results.first?.reason).isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), Data([42]))
    }

    func testCancelled() throws {
        let bytes = Data(repeating: 7, count: 3_000_000)
        try put("Downloads/a.txt", bytes)
        try put("Downloads/b.txt", bytes)
        let report = try scan()
        let entry = try XCTUnwrap(report.entries.first { $0.canTrash })
        XCTAssertThrowsError(try Scanner.openVerified(entry, in: report, cancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
        var callbacks = 0
        XCTAssertThrowsError(try Duplicates.check(in: report, progress: { _ in callbacks += 1 },
                                                 cancelled: { callbacks > 0 })) {
            XCTAssertTrue($0 is CancellationError)
        }
        let unique = try put("Downloads/unique.txt")
        let review = Review(report: try scan())
        let results = review.move([unique.path], cancelled: { true }, trash: { _ in
            XCTFail("cancelled before move")
            return nil
        })
        XCTAssertEqual(results.first?.moved, false)
        XCTAssertFalse(try XCTUnwrap(results.first?.reason).isEmpty)
    }

    func testCancellationStopsDigestDuringBlockReads() throws {
        try put("Downloads/large.zip", Data(repeating: 1, count: 1_048_576))
        let report = try scan()
        let entry = try XCTUnwrap(report.entries.first { $0.canTrash })
        try Scanner.localOnly {
            let handle = try Scanner.openVerified(entry, in: report)
            defer { try? handle.close() }
            let fd = handle.fileDescriptor
            XCTAssertThrowsError(try Duplicates.digest(fd, of: entry, cancelled: {
                lseek(fd, 0, SEEK_CUR) > 0
            })) {
                XCTAssertTrue($0 is CancellationError)
            }
            let offset = lseek(fd, 0, SEEK_CUR)
            XCTAssertGreaterThan(offset, 0)
            XCTAssertLessThan(offset, entry.logicalBytes)
        }
    }

    func testChangedDuringCheckIsReportedAndLocked() throws {
        let a = try put("Downloads/a.txt")
        let b = try put("Downloads/b.txt")
        let report = try scan()
        try Data([1]).write(to: b, options: .atomic)
        var updates = [ReviewProgress]()
        let result = try Duplicates.check(in: report, progress: { updates.append($0) })
        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertTrue(result.skipped.contains { $0.path == b.path && !$0.reason.isEmpty })
        XCTAssertEqual(updates.last?.completed, 2)
        XCTAssertEqual(updates.last?.total, 2)
        XCTAssertThrowsError(try Duplicates.groups(in: report))
        assertBlocked(Review(report: report, checked: result), [a.path, b.path])
    }

    func testChangeDuringMultiFileCheckLocksWholeSizeBucket() throws {
        let bytes = Data(repeating: 7, count: 1_048_576)
        for i in 0..<4 { try put("Downloads/\(i).zip", bytes) }
        let report = try scan()
        let files = report.entries.filter(\.canTrash)
        let last = try XCTUnwrap(files.last)
        var replaced = false
        let result = try Duplicates.check(in: report, progress: { update in
            guard !replaced, update.completed == 0 else { return }
            XCTAssertNotEqual(update.path, last.path)
            // Replace the final member after comparison starts, before it is opened.
            do { try bytes.write(to: last.url, options: .atomic) }
            catch { XCTFail(error.localizedDescription) }
            replaced = true
        })
        XCTAssertTrue(replaced)
        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertTrue(result.skipped.contains { $0.path == last.path })
        XCTAssertEqual(result.skipped.reduce(0) { $0 + $1.count }, 4)
        assertBlocked(Review(report: report, checked: result), Set(files.map(\.id)))
    }

    func testResourceForkExcluded() throws {
        try put("Downloads/a.txt")
        let b = try put("Downloads/b.txt")
        let data = Data([4, 5, 6])
        let rc = data.withUnsafeBytes {
            setxattr(b.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0)
        }
        XCTAssertEqual(rc, 0)
        let result = try Duplicates.check(in: scan())
        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertTrue(result.skipped.contains { $0.path == b.path })
    }

    func testConcurrentCancelAtLastProgressCannotReturnGroups() throws {
        try put("Downloads/a.txt")
        try put("Desktop/b.txt")
        var cancelled = false
        XCTAssertThrowsError(try Duplicates.check(in: scan(), progress: {
            if $0.completed == $0.total { cancelled = true }
        }, cancelled: { cancelled })) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testIndependentGroupsAndEmptyFiles() throws {
        let first = Data(repeating: 55, count: 4096)
        var second = first
        second[2048] = 8
        let a = try put("Downloads/a.txt", first).path
        let b = try put("Desktop/b.zip", second).path
        let c = try put("Documents/c.pdf", first).path
        let d = try put("Documents/d.mov", second).path
        let e = try put("Downloads/e.txt", Data()).path
        let f = try put("Downloads/f.txt", Data()).path
        let report = try scan()
        let result = try Duplicates.check(in: report)
        XCTAssertEqual(Set(result.groups.map { Set($0) }), [[a, c], [b, d], [e, f]])
        let review = Review(report: report, checked: result)
        XCTAssertTrue(review.canSelect(e, selected: [a, b]))
        XCTAssertFalse(review.canSelect(d, selected: [a, b, e]))
        assertBlocked(review, [a, b, c, d, e, f])
    }

    func testTwoMatchingPrefixesStillRequireExactComparison() throws {
        var bytes = Data(repeating: 7, count: 1_048_576)
        try put("Downloads/a.zip", bytes)
        bytes[600_000] = 8
        try put("Downloads/b.zip", bytes)
        let report = try scan()
        XCTAssertEqual(report.entries.filter(\.canTrash).count, 2)
        XCTAssertTrue(try Duplicates.groups(in: report).isEmpty)
    }

    func testManyCommonPrefixesAvoidPairwiseRereads() throws {
        // Compare cancellation checkpoints for the same directory and file sizes.
        // This captures repeated opens and block reads without a wall-clock threshold.
        func checkpoints(differenceAt position: Int) throws -> Int {
            var bytes = Data(repeating: 0, count: 1_048_576)
            var pair = Set<String>()
            for i in 0..<32 {
                bytes[position] = UInt8(i)
                let file = try put("Downloads/\(i).zip", bytes)
                if i == 31 { pair.insert(file.path) }
            }
            pair.insert(try put("Downloads/copy.zip", bytes).path)
            let report = try scan()
            XCTAssertEqual(report.entries.filter(\.canTrash).count, 33)
            var checks = 0
            let groups = try Duplicates.groups(in: report, cancelled: {
                checks += 1
                return false
            })
            XCTAssertEqual(groups.map { Set($0) }, [pair])
            return checks
        }
        let distinct = try checkpoints(differenceAt: 0)
        let sameEnds = try checkpoints(differenceAt: 800_000)
        XCTAssertLessThan(sameEnds, distinct * 4)
    }

    func testCancelMidBatchPreservesFirstReceiptAndLeavesRest() throws {
        let a = try put("Downloads/a.txt", Data([1]))
        let b = try put("Downloads/b.txt", Data([2, 3]))
        let review = Review(report: try scan())
        var cancelled = false
        let destination = home.appending(path: "moved.txt")
        var updates = [ReviewProgress]()
        let results = review.move([a.path, b.path], progress: { updates.append($0) }, cancelled: { cancelled }) { source in
            XCTAssertEqual(getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD),
                           IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
            try self.fm.moveItem(at: source, to: destination)
            cancelled = true
            return destination
        }
        XCTAssertEqual(results.map(\.moved), [true, false])
        XCTAssertEqual(results.first?.trashURL, destination)
        XCTAssertEqual(try Data(contentsOf: b), Data([2, 3]))
        XCTAssertEqual(updates.last?.completed, 2)
    }

    func testOverlappingMovesCannotConsumeEachOthersKeeper() throws {
        let a = try put("Downloads/a.txt")
        let b = try put("Desktop/b.txt")
        let report = try scan()
        let checked = try Duplicates.check(in: report)
        let review = Review(report: report, checked: checked)
        let destination = home.appending(path: "moved.txt")
        let first = review.move([a.path], trash: { source in
            self.assertBlocked(Review(report: report, checked: checked), [b.path])
            try self.fm.moveItem(at: source, to: destination)
            return destination
        })
        XCTAssertEqual(first.first?.moved, true)
        XCTAssertEqual(try Data(contentsOf: b), Data([42]))
    }

    func testSystemTrashAndRestore() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SLIM_TEST_SYSTEM_TRASH"] == "1",
                          "设置 SLIM_TEST_SYSTEM_TRASH=1 才会将独立临时样本移入系统废纸篓并还原。")
        let bytes = Data(UUID().uuidString.utf8)
        let file = try put("Downloads/Slim-\(UUID()).txt", bytes)
        let results = Review(report: try scan()).move([file.path])
        let receipt = try XCTUnwrap(results.first)
        let trashed = try XCTUnwrap(receipt.trashURL)
        let absent = !fm.fileExists(atPath: file.path)
        try fm.moveItem(at: trashed, to: file)
        XCTAssertTrue(receipt.moved)
        XCTAssertEqual(receipt.id, file.path)
        XCTAssertTrue(absent)
        XCTAssertFalse(fm.fileExists(atPath: trashed.path))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
