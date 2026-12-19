import Darwin
import Foundation

public struct FileID: Hashable, Sendable {
    public let device: dev_t
    public let inode: ino_t

    init(_ value: stat) {
        device = value.st_dev
        inode = value.st_ino
    }
}

public enum Kind: String, CaseIterable, Sendable {
    case ordinary = "个人文件"
    case installer = "安装包"
    case archive = "压缩包"
    case media = "媒体"
    case model = "模型"
    case project = "项目与源码"
    case cache = "开发缓存"
    case protected = "受保护"
    case trash = "废纸篓"
}

public struct Entry: Identifiable, Hashable, Sendable {
    public let path: String
    public var id: String { path }
    public var url: URL { URL(filePath: path, directoryHint: isDirectory ? .isDirectory : .notDirectory) }
    // A leading combining mark can join "/" into one Swift Character.
    public var name: String { (path as NSString).lastPathComponent }
    public let identity: FileID
    public let isDirectory: Bool
    public let logicalBytes: Int64
    public let allocatedBytes: Int64
    public let modified: Date
    public let kind: Kind
    public let canTrash: Bool
    public let reason: String
    public let impact: String
}

public struct ProgressInfo: Sendable {
    public let path: String
    public let visitedCount: Int
    public let allocatedBytes: Int64
}

public struct Skip: Sendable, Hashable {
    public let path: String
    public let reason: String
    public let count: Int
}

public struct Report: Sendable {
    package let sessionID = UUID()

    package func validCheck(_ checked: DuplicateCheck?) -> DuplicateCheck? {
        checked?.sessionID == sessionID ? checked : nil
    }

    public let root: URL
    public let home: URL
    public let entries: [Entry]
    public var directories: [Entry] { entries.filter(\.isDirectory) }
    public let allocatedBytes: Int64
    public let visitedCount: Int
    public let skipped: [Skip]
    /// Small, protected descendants folded into their nearest retained directory.
    public let omittedCount: Int
    let witnesses: [String: Witness]
}

// Preserve full timestamp precision including ctime. Never use a rounded UI date for validation.
struct Stamp: Equatable, Sendable {
    let identity: FileID
    let size: Int64
    let blocks: Int64
    let mode: mode_t
    let flags: UInt32
    let links: nlink_t
    let modified, mNanos, changed, cNanos: Int

    init(_ value: stat) {
        identity = FileID(value)
        size = value.st_size
        blocks = value.st_blocks
        mode = value.st_mode
        flags = value.st_flags
        links = value.st_nlink
        modified = value.st_mtimespec.tv_sec
        mNanos = value.st_mtimespec.tv_nsec
        changed = value.st_ctimespec.tv_sec
        cNanos = value.st_ctimespec.tv_nsec
    }

    var date: Date { Date(timeIntervalSince1970: Double(modified) + Double(mNanos) / 1e9) }
}

struct Witness: Equatable, Sendable {
    let parents: [FileID]
    let item: Stamp
    let descendants: [String: Stamp]
}
