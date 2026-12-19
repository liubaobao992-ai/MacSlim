import Foundation
import XCTest
@testable import SlimCore

final class FileGuidanceTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    @discardableResult
    private func sample(_ relativePath: String) throws -> URL {
        let file = home.appending(path: relativePath, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
        return file
    }

    private func entry(_ path: String) throws -> Entry {
        let file = try sample(path)
        let report = try Scanner.scan(root: file.deletingLastPathComponent(), home: home)
        return try XCTUnwrap(report.entries.first { $0.path == file.path })
    }

    func testPersonalFormatsSuggestWhatToCheck() throws {
        let cases = [
            ("Downloads/App.DMG", "磁盘映像", "安装"),
            ("Downloads/old.IPSW", "固件", "恢复"),
            ("Downloads/照片.tar.gz", "压缩", "解压"),
            ("Documents/票据.pdf", "PDF", "备份"),
            ("Pictures/封面.heic", "图片", "原图"),
            ("Movies/demo.MOV", "视频", "剪辑"),
            ("Music/live.flac", "音频", "原始"),
            ("Movies/caption.srt", "字幕", "视频")
        ]
        for (path, purpose, advice) in cases {
            let item = try entry(path)
            XCTAssertTrue(item.canTrash, path)
            XCTAssertEqual(item.guidance.verdict, .review, path)
            XCTAssertTrue(item.guidance.purpose.contains(purpose), path)
            XCTAssertTrue(item.guidance.advice.contains(advice), path)
        }
    }

    func testProtectedContextTakesPriorityOverFamiliarExtension() throws {
        for (path, hint) in [
            ("Downloads/movie.DOWNLOAD/movie.mp4", "下载"),
            ("Pictures/资料.photoslibrary/image.jpg", "图库"),
            ("Documents/旧备份/hello.zip", "备份"),
            ("Library/Application Support/App/data.sqlite", "数据库"),
            ("Library/Containers/App/asset.jpg", "应用"),
            ("Library/Containers/com.docker.docker/Data/Docker.raw", "Docker"),
            ("Documents/Virt.vmwarevm/test.vmdk", "虚拟机"),
            ("Documents/Windows.utm/Windows.iso", "虚拟机"),
            ("Downloads/Group Containers/App/name.txt", "应用"),
            ("Documents/CoreSimulator/Devices/A/asset.jpg", "模拟器"),
            ("Desktop/Caches/clip.mp4", "缓存"),
            ("Library/Developer/CoreSimulator/Devices/A/asset.jpg", "模拟器"),
            ("Library/Developer/Xcode/Archives/App.xcarchive/file", "归档"),
            ("Library/Preferences/demo.plist", "设置"),
            ("Library/Logs/demo.log", "日志"),
            ("Library/Caches/demo/media.dat", "缓存"),
            ("Documents/src/icon.png", "项目"),
            ("Documents/Model/weights.safetensors", "模型"),
            (".Trash/App.pkg", "废纸篓")
        ] {
            let item = try entry(path)
            XCTAssertFalse(item.canTrash, path)
            XCTAssertEqual(item.guidance.verdict, .keep, path)
            XCTAssertTrue(item.guidance.purpose.contains(hint), path)
        }
    }

    func testUnknownAndReadOnlyItemsNeverRecommendDeletion() throws {
        let unknown = try entry("Downloads/mystery.notrecognized")
        XCTAssertEqual(unknown.guidance.verdict, .unknown)
        XCTAssertTrue(unknown.guidance.advice.contains("访达"))
        XCTAssertEqual(try entry("Downloads/no-extension").guidance.verdict, .unknown)
        XCTAssertEqual(try entry("Downloads/random.bin").guidance.verdict, .unknown)
        try sample("Documents/Invoices/2025.pdf")
        let source = try sample("Desktop/linked.txt")
        try FileManager.default.linkItem(at: source, to: home.appending(path: "Desktop/copy.txt"))
        let report = try Scanner.scan(root: home, home: home)
        XCTAssertEqual(report.entries.first { $0.name == "Invoices" }?.guidance.verdict, .inspect)
        let linked = try XCTUnwrap(report.entries.first { $0.name == "linked.txt" })
        XCTAssertFalse(linked.canTrash)
        XCTAssertEqual(linked.guidance.verdict, .keep)
        for item in report.entries {
            XCTAssertEqual(item.guidance.verdict == .review, item.canTrash, item.path)
        }
    }

    func testOnlyVerifiedBuildOutputGetsReviewVerdict() throws {
        let base = "Documents/Demo/.build/arm64-apple-macosx/"
        try sample("Documents/Demo/Package.swift")
        try sample(base + "debug/main.o")
        try sample(base + "release/unknown.data")
        let report = try Scanner.scan(root: home, home: home)
        let output = try XCTUnwrap(report.entries.first { $0.name == "debug" })
        XCTAssertEqual(output.guidance.verdict, .review)
        XCTAssertTrue(output.guidance.advice.contains("编译"))
        for item in report.entries where !item.canTrash {
            XCTAssertNotEqual(item.guidance.verdict, .review, item.path)
        }
    }
}
