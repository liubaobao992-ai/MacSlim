import Foundation
import XCTest
@testable import SlimCore

final class ScannerTests: XCTestCase {
    private let fm = FileManager.default
    private let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)

    override func setUpWithError() throws {
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: home)
    }

    @discardableResult
    private func put(_ name: String) throws -> URL {
        let url = home.appending(path: name, directoryHint: .notDirectory)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 65, count: 8192).write(to: url)
        return url
    }

    private func entry(_ name: String, in report: Report) throws -> Entry {
        try XCTUnwrap(report.entries.first { $0.id == home.path + "/" + name }, name)
    }

    func testProtection() throws {
        let forbidden = [
            "Downloads/模型.safetensors", "Documents/demo.swift", "Desktop/build/out.zip",
            "Documents/备份/1.jpg", "Downloads/demo.app/Contents/data.txt", "Pictures/A.photoslibrary/a.jpg",
            "Documents/repo/sub/README.txt", "Downloads/demo/notes.pdf", "Other/video.mov",
            "Downloads/ComfyUI-Shared/nested/foo.bin", "Documents/.hidden/file.txt", "Downloads/server.key"
        ]
        try put("Documents/repo/.git/config")
        try put("Downloads/demo/Package.swift")
        for name in forbidden { try put(name) }
        try put("Downloads/电脑瘦身验收-UUID/archive.zip")
        let report = try Scanner.scan(root: home, home: home)
        let model = try entry(forbidden[0], in: report)
        let source = try entry(forbidden[1], in: report)
        let download = try entry("Downloads/电脑瘦身验收-UUID/archive.zip", in: report)
        XCTAssertFalse(model.canTrash)
        XCTAssertFalse(source.canTrash)
        XCTAssertTrue(download.canTrash)
        XCTAssertEqual(download.kind, .archive)
        for name in forbidden {
            let folder = home.appending(path: name).deletingLastPathComponent()
            let scoped = try Scanner.scan(root: folder, home: home)
            XCTAssertFalse(try entry(name, in: scoped).canTrash, name)
        }
        XCTAssertFalse(report.entries.contains { $0.isDirectory && $0.canTrash })
    }

    func testUnfinishedDownloadsProtectNestedFilesAndCacheOutputs() throws {
        let suffixes = ["incomplete", "crdownload", "PART", "partial", "download"]
        for suffix in suffixes {
            try put("Downloads/video.mp4." + suffix)
            let child = try put("Downloads/movie." + suffix + "/movie.mp4")
            let scoped = try Scanner.scan(root: child.deletingLastPathComponent(), home: home)
            XCTAssertFalse(try XCTUnwrap(scoped.entries.first).canTrash, suffix)
        }
        try put("Documents/demo/Package.swift")
        try put("Documents/demo/.build/arm64-apple-macosx/debug/obj.download/out.o")
        let full = try Scanner.scan(root: home, home: home)
        XCTAssertEqual(full.entries.filter { !$0.isDirectory && $0.name.hasPrefix("video.") }.count, suffixes.count)
        XCTAssertTrue(full.entries.filter(\.canTrash).isEmpty)
    }

    func testCombiningMarkCannotHidePathBoundariesWhenRescanning() throws {
        // The combining mark joins the slash as one Swift Character, but not on disk.
        let name = "\u{0301}片段.mp4"
        let partial = "Downloads/movie.download/\u{0301}part/片段.mp4"
        let file = try put(partial)
        let scoped = try Scanner.scan(root: file.deletingLastPathComponent(), home: home)
        let item = try entry(partial, in: scoped)
        XCTAssertEqual(item.name, "片段.mp4")
        XCTAssertTrue(item.mayBePartialDownload)
        XCTAssertFalse(item.canTrash)
        XCTAssertThrowsError(try Scanner.revalidate(item, in: scoped))

        let ordinary = "Documents/" + name
        try put(ordinary)
        let full = try Scanner.scan(root: home, home: home)
        let regular = try entry(ordinary, in: full)
        XCTAssertEqual(regular.name, name)
        XCTAssertTrue(regular.canTrash)
        XCTAssertNoThrow(try Scanner.revalidate(regular, in: full))
        let folder = try Scanner.scan(root: regular.url.deletingLastPathComponent(), home: home)
        XCTAssertNoThrow(try Scanner.revalidate(entry(ordinary, in: folder), in: folder))

        let disguised = "Library/Developer/Xcode/DerivedData/App-123/\u{0301}extra/Build/Intermediates.noindex"
        try put(disguised + "/object.o")
        let build = home.appending(path: disguised).deletingLastPathComponent()
        let caches = try Scanner.scan(root: build, home: home)
        XCTAssertFalse(try entry(disguised, in: caches).canTrash)
    }

    func testHiddenDotAndAmbiguousDisplayNamesStayReadOnly() throws {
        let paths = [
            "Downloads/.\u{0301}hidden.txt", "Documents/.\u{0301}private/note.txt",
            "Documents/two\nlines.pdf", "Movies/clip\u{202E}gpj.mp4",
            "Desktop/direction\u{2067}/example.zip", "Pictures/name\u{2028}line.png"
        ]
        for path in paths {
            let url = try put(path)
            let report = try Scanner.scan(root: url.deletingLastPathComponent(), home: home)
            let item = try entry(path, in: report)
            XCTAssertFalse(item.canTrash, path.debugDescription)
            XCTAssertGreaterThan(item.allocatedBytes, 0)
            XCTAssertThrowsError(try Scanner.revalidate(item, in: report))
        }
        let emoji = "Downloads/家庭👩‍👩‍👧‍👦.jpg"
        try put(emoji)
        let full = try Scanner.scan(root: home, home: home)
        XCTAssertTrue(try entry(emoji, in: full).canTrash)
    }

    func testAccounting() throws {
        let item = try put("Downloads/one")
        try fm.linkItem(at: item, to: home.appending(path: "Downloads/two"))
        let outside = try put("Documents/not-a-child")
        try fm.createSymbolicLink(at: home.appending(path: "Downloads/link"), withDestinationURL: outside.deletingLastPathComponent())
        var info = stat()
        XCTAssertEqual(lstat(item.path, &info), 0)
        let report = try Scanner.scan(root: item.deletingLastPathComponent(), home: home)
        XCTAssertEqual(report.allocatedBytes, info.st_blocks * 512)
        XCTAssertEqual(report.entries.reduce(0) { $0 + $1.allocatedBytes }, report.allocatedBytes)
        XCTAssertFalse(report.entries.contains { $0.canTrash || $0.name == "not-a-child" })
        XCTAssertTrue(report.skipped.contains { $0.path.hasSuffix("/link") })
        XCTAssertThrowsError(try Scanner.scan(root: home.appending(path: "Downloads/link"), home: home))
    }

    func testCancel() throws {
        for i in 0..<30 { try put("Documents/\(i).txt") }
        var progress = [ProgressInfo]()
        var checks = 0
        XCTAssertThrowsError(try Scanner.scan(root: home, home: home, progress: { progress.append($0) }) {
            checks += 1
            return checks >= 10
        }) { XCTAssertTrue($0 is CancellationError) }
        let report = try Scanner.scan(root: home, home: home, progress: { progress.append($0) })
        XCTAssertEqual(progress.last?.visitedCount, report.visitedCount)
        XCTAssertEqual(progress.last?.allocatedBytes, report.allocatedBytes)
        XCTAssertLessThan(progress.count, 30)
    }

    func testHiddenAndLargeProtectedItems() throws {
        try put(".sushi/models/a.data")
        try put(".Trash/folder/old.mp4")
        try put("Documents/ComfyUI-Shared/assets/a.file")
        let large = try put("Library/Container/app/path/to/file.data")
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: 120_000_000)
        try handle.close()
        try put("Library/Container/app/path/to/small.data")
        try put("Library/CloudStorage/Test/doc.txt")
        try put("Documents/.old.icloud")
        let report = try Scanner.scan(root: home, home: home)
        for name in [".sushi/models", ".Trash", "Documents/ComfyUI-Shared"] {
            let dir = try entry(name, in: report)
            XCTAssertGreaterThan(dir.allocatedBytes, 0)
            XCTAssertFalse(dir.canTrash)
        }
        XCTAssertEqual(try entry(".Trash", in: report).kind, .trash)
        XCTAssertEqual(try entry(".sushi/models", in: report).kind, .model)
        XCTAssertTrue(report.entries.contains { $0.name == "file.data" && !$0.canTrash })
        XCTAssertGreaterThan(report.omittedCount, 0)
        XCTAssertFalse(report.entries.contains { $0.name == "doc.txt" || $0.name == ".old.icloud" })
        let scoped = try Scanner.scan(root: large.deletingLastPathComponent(), home: home)
        XCTAssertTrue(scoped.entries.contains { $0.name == "small.data" && !$0.canTrash })
    }

    func testCacheRecognitionAndSnapshot() throws {
        let swift = "Documents/repo/.build/arm64-apple-macosx/debug"
        let xcode = "Library/Developer/Xcode/DerivedData/MyApp-abcdef/Build/Intermediates.noindex"
        try put("Documents/repo/Package.swift")
        let child = try put(swift + "/nested/main.o")
        try put(xcode + "/file.o")
        try put("Downloads/Fake/.build/arm64-apple-macosx/debug/file.o")
        try put("Documents/repo/.build/arm64-apple-macosx/release/model.gguf")
        let report = try Scanner.scan(root: home, home: home)
        XCTAssertEqual(Set(report.entries.filter(\.canTrash).map(\.path)), [home.path + "/" + swift, home.path + "/" + xcode])
        let cache = try entry(swift, in: report)
        XCTAssertEqual(cache.kind, .cache)
        XCTAssertNoThrow(try Scanner.revalidate(cache, in: report))
        try Data(repeating: 33, count: 8192).write(to: child)
        XCTAssertThrowsError(try Scanner.revalidate(cache, in: report))
        try put(xcode + "/more.o")
        XCTAssertThrowsError(try Scanner.revalidate(entry(xcode, in: report), in: report))
    }

    func testOnlyKnownBuildOutputs() throws {
        try put("Documents/P/Package.swift")
        let prefix = "Documents/P/.build"
        for (arch, extra) in [("arm64", "credentials.key"), ("x86_64", "unknown.sqlite")] {
            let path = prefix + "/" + arch + "-apple-macosx/debug/"
            try put(path + "known.o")
            try put(path + extra)
        }
        try put(".cache/project/obj.o")
        try put("Library/Developer/Xcode/DerivedData/Example-abc/Build/Other/file.o")
        let report = try Scanner.scan(root: home, home: home)
        XCTAssertFalse(report.entries.contains(where: \.canTrash))
        for name in [prefix, ".cache", "Library/Developer", "Library/Developer/Xcode/DerivedData"] {
            XCTAssertEqual(try entry(name, in: report).kind, .cache)
        }
    }

    func testSameFolderSourceProtectsMedia() throws {
        try put("Downloads/Example/App.swift")
        try put("Downloads/Example/nested/image.jpg")
        try put("Downloads/我的备份/image.jpg")
        let report = try Scanner.scan(root: home, home: home)
        XCTAssertFalse(report.entries.contains(where: \.canTrash))
    }

    func testSymlinkCannotAuthorizeCache() throws {
        let outside = try put("Documents/external.txt")
        try put("Downloads/demo/.build/arm64-apple-macosx/release/app.o")
        let link = home.appending(path: "Downloads/demo/Package.swift")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        let report = try Scanner.scan(root: home, home: home)
        XCTAssertFalse(report.entries.contains { $0.isDirectory && $0.canTrash })
    }

    func testUnreadableFileIsReported() throws {
        let item = try put("Downloads/inaccessible.txt")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: item.path)
        let report = try Scanner.scan(root: home, home: home)
        XCTAssertTrue(report.skipped.contains { $0.path == item.path })
        XCTAssertFalse(report.entries.contains { $0.path == item.path })
    }

    func testBackupFileNamesBeforeFormatWhitelist() throws {
        let backups = ["Downloads/手机备份.zip", "Documents/BACKUP.tar.gz", "Desktop/photo-backup.jpg"]
        for path in backups { try put(path) }
        try put("Downloads/Project.zip")
        let report = try Scanner.scan(root: home, home: home)
        for path in backups {
            let item = try entry(path, in: report)
            XCTAssertFalse(item.canTrash, path)
            XCTAssertThrowsError(try Scanner.revalidate(item, in: report))
        }
        XCTAssertTrue(try entry("Downloads/Project.zip", in: report).canTrash)
    }

    func testCacheRejectsBackupsHiddenReposAndEmptyTrees() throws {
        let cases = ["我的备份/main.o", "results-backup.o", "nested/.git/config.o", "only-folders/",
                     ".\u{0301}hidden.o", "obscured\u{202E}/main.o", "nested/line\nbreak.o",
                     "nested/src/main.o", "nested/media.tvlibrary/track.o"]
        for (index, child) in cases.enumerated() {
            let repo = "Documents/repo-\(index)"
            try put(repo + "/Package.swift")
            let cache = repo + "/.build/arm64-apple-macosx/debug"
            if child.hasSuffix("/") {
                try fm.createDirectory(at: home.appending(path: cache + "/" + child), withIntermediateDirectories: true)
            } else {
                try put(cache + "/" + child)
            }
            let report = try Scanner.scan(root: home.appending(path: repo), home: home)
            XCTAssertFalse(try entry(cache, in: report).canTrash, child)
        }
    }

    func testNativePackagesProtectRescopedResources() throws {
        let bundles = ["Example.prefPane", "Unregistered.custombundle"]
        for bundle in bundles {
            let path = "Downloads/" + bundle + "/Contents"
            if bundle.hasSuffix("custombundle") { try put(path + "/Info.plist") }
            let image = path + "/Resources/icon.png"
            let url = try put(image)
            let full = try Scanner.scan(root: home, home: home)
            XCTAssertFalse(full.entries.contains { $0.id == url.path && $0.canTrash }, bundle)
            let scoped = try Scanner.scan(root: url.deletingLastPathComponent(), home: home)
            XCTAssertFalse(try entry(image, in: scoped).canTrash, bundle)
        }
    }

    func testManagedMediaUsesMarkersAndRechecksAncestors() throws {
        let paths = ["Documents/库/plays/1.mp4", "Documents/库/avatars/p.png", "Movies/Data/assets/1.mov"]
        for path in paths { try put(path) }
        try put("Documents/index.json")
        try put("Documents/.tmp")
        try put("Documents/normal.jpg")
        let original = try Scanner.scan(root: home, home: home)
        for marker in ["Documents/库/index.json", "Documents/库/.tmp", "Movies/Data/.native-writer.lock"] {
            try put(marker)
        }
        let updated = try Scanner.scan(root: home, home: home)
        XCTAssertTrue(try entry("Documents/normal.jpg", in: updated).canTrash)
        for path in paths {
            let item = try entry(path, in: original)
            XCTAssertTrue(item.canTrash)
            XCTAssertThrowsError(try Scanner.revalidate(item, in: original))
            XCTAssertFalse(updated.entries.contains { $0.id == item.id && $0.canTrash })
            let scoped = try Scanner.scan(root: item.url.deletingLastPathComponent(), home: home)
            XCTAssertFalse(try entry(path, in: scoped).canTrash, path)
        }
    }

    func testSiblingMarkersProtectResourcesAcrossScopesAndRevalidation() throws {
        let samples = [
            ("Documents/Demo", "src/main.swift", "assets/a.png"),
            ("Documents/Demo", "src/main.swift", "README.md"),
            ("Downloads/Swift", "Sources/main.swift", "notes.md"),
            ("Desktop/Web", "node_modules/lib/mod.js", "images/logo.png"),
            ("Desktop/ML", ".venv/bin/python", "dataset.csv"),
            ("Pictures/App", "Images.xcassets/Icon/icon.png", "image.jpg"),
            ("Music/Music", "Music Library.musiclibrary/index", "Media.localized/song.mp3"),
            ("Movies/TV", "TV Library.tvlibrary/index", "Media.localized/show.mov")
        ]
        for (base, _, resource) in samples { try put(base + "/" + resource) }
        try put("Downloads/src/main.swift")
        try put("Downloads/TV.tvlibrary/show.mp4")
        try put("Downloads/Images.xcassets/Icon/icon.png")
        try put("Downloads/normal.zip")
        let original = try Scanner.scan(root: home, home: home)
        for (base, marker, _) in samples { try put(base + "/" + marker) }
        let updated = try Scanner.scan(root: home, home: home)
        XCTAssertEqual(updated.entries.filter(\.canTrash).map(\.name), ["normal.zip"])
        for (base, _, resource) in samples {
            let path = base + "/" + resource
            let item = try entry(path, in: original)
            XCTAssertTrue(item.canTrash, path)
            XCTAssertThrowsError(try Scanner.revalidate(item, in: original), path)
            let scoped = try Scanner.scan(root: item.url.deletingLastPathComponent(), home: home)
            XCTAssertFalse(try entry(path, in: scoped).canTrash, path)
        }
    }

    func testParentScanIsReadOnlyEvenForRecognizedOutputs() throws {
        let user = home.appending(path: "User", directoryHint: .isDirectory)
        let file = "User/Downloads/photo.jpg"
        let cache = "User/Library/Developer/Xcode/DerivedData/Demo-123/Build/Intermediates.noindex"
        try put(file)
        try put(cache + "/file.o")
        let outer = try Scanner.scan(root: home, home: user)
        let inner = try Scanner.scan(root: user, home: user)
        XCTAssertEqual(outer.allocatedBytes, inner.allocatedBytes)
        XCTAssertEqual(try entry(file, in: outer).kind, .media)
        XCTAssertEqual(try entry(cache, in: outer).kind, .cache)
        XCTAssertFalse(outer.entries.contains(where: \.canTrash))
        XCTAssertTrue(outer.witnesses.isEmpty)
        XCTAssertEqual(inner.entries.filter(\.canTrash).count, 2)
        for item in inner.entries where item.canTrash {
            XCTAssertNoThrow(try Scanner.revalidate(item, in: inner))
            XCTAssertThrowsError(try Scanner.revalidate(item, in: outer))
        }
    }

    func testSkippedLocationsSurviveFloodOfLinks() throws {
        // Whichever directory is enumerated first, the second error follows 501 links.
        var denied = Set<String>()
        for folder in ["Documents", "Downloads"] {
            let file = try put(folder + "/inaccessible.txt")
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            denied.insert(file.path)
            for i in 0..<501 {
                try fm.createSymbolicLink(at: home.appending(path: folder + "/link-\(i)"),
                                          withDestinationURL: file)
            }
        }
        let report = try Scanner.scan(root: home, home: home)
        XCTAssertEqual(Set(report.skipped.prefix(2).map(\.path)), denied)
        XCTAssertEqual(report.skipped.reduce(0) { $0 + $1.count }, 1004)
        XCTAssertLessThanOrEqual(report.skipped.count, 103)
    }

    func testChangedPolicyAndIdentity() throws {
        let name = "Documents/notes/sub/doc.txt"
        let item = try put(name)
        let report = try Scanner.scan(root: item.deletingLastPathComponent(), home: home)
        let file = try entry(name, in: report)
        XCTAssertTrue(file.canTrash)
        let handle = try Scanner.openVerified(file, in: report)
        XCTAssertEqual(try handle.read(upToCount: 1), Data([65]))
        try handle.close()
        let marker = try put("Documents/notes/Package.swift")
        XCTAssertThrowsError(try Scanner.revalidate(file, in: report))
        XCTAssertThrowsError(try Scanner.openVerified(file, in: report))
        try fm.removeItem(at: marker)
        try fm.moveItem(at: item, to: home.appending(path: "old"))
        try put(name)
        XCTAssertThrowsError(try Scanner.revalidate(file, in: report))
    }
}
