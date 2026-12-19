import Darwin
import Foundation

private struct ScanFailure: LocalizedError {
    let description: String
    var errorDescription: String? { description }

    init(_ message: String = "路径、内容或保护规则已变化") { description = message }
    static var system: Self { ScanFailure("无法读取（\(String(cString: strerror(errno)))）") }
}

public enum Scanner {
    package static let skipDetailsPerReason = 100

    public static func scan(
        root: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
        progress: (ProgressInfo) -> Void = { _ in }, cancelled: () -> Bool = { false }
    ) throws -> Report {
        try localOnly {
            try Walk(root: root, home: home).run(progress: progress, cancelled: cancelled)
        }
    }

    /// Re-run the same classification on just this branch, including its ancestors.
    public static func revalidate(
        _ entry: Entry, in report: Report, cancelled: () -> Bool = { false }
    ) throws {
        guard entry.canTrash, let witness = report.witnesses[entry.path],
              entry.path.utf8.starts(with: (report.root.path + "/").utf8)
        else { throw ScanFailure("未获准处理此项目") }
        let current = try localOnly {
            try Walk(root: entry.url.deletingLastPathComponent(), home: report.home, target: entry.name)
                .run(progress: { _ in }, cancelled: cancelled)
        }
        guard current.witnesses[entry.path] == witness,
              current.entries.contains(entry) else { throw ScanFailure() }
    }

    /// The returned handle pins the checked file even if the user subsequently renames it.
    public static func openVerified(
        _ entry: Entry, in report: Report, cancelled: () -> Bool = { false }
    ) throws -> FileHandle {
        guard !entry.isDirectory else { throw ScanFailure("不可读取目录") }
        try revalidate(entry, in: report, cancelled: cancelled)
        return try localOnly {
            let fd = open(physical(entry.path), O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw ScanFailure.system }
            var info = stat()
            guard fstat(fd, &info) == 0, Stamp(info) == report.witnesses[entry.path]?.item else {
                close(fd)
                throw ScanFailure()
            }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
    }

    // Deny materialization even if a file changes between checking SF_DATALESS and opening it.
    static func localOnly<T>(_ body: () throws -> T) throws -> T {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(type, scope)
        guard previous >= 0, setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0
        else { throw ScanFailure("无法禁止云端下载，扫描已停止") }
        defer { setiopolicy_np(type, scope, previous) }
        return try body()
    }
}

private struct Totals {
    var logical: Int64 = 0
    var allocated: Int64 = 0

    mutating func add(_ child: Self) {
        logical += child.logical
        allocated += child.allocated
    }

    var large: Bool { max(logical, allocated) >= 100_000_000 }
}

private struct Scope {
    var kind: Kind = .protected
    var personal = false
    var swiftBuild: String?
    var projectRoot = false
}

/// Only candidate build outputs receive a per-child snapshot. A single incomplete
/// subtree (including an unreadable name, link or mount) invalidates the entire candidate.
private final class CacheSnapshot {
    var valid = true
    var members = [String: Stamp]()
    var hasArtifact = false

    func include(_ path: String, _ info: stat) {
        guard valid else { return }
        if info.st_mode & S_IFMT == S_IFREG { hasArtifact = true }
        valid = members.updateValue(Stamp(info), forKey: path) == nil
    }
}

private final class Walk {
    let root: URL
    let home: URL
    let target: String?
    var device: dev_t = 0
    var visited = 0
    var omitted = 0
    var allocated: Int64 = 0
    var nextUpdate: UInt64 = 0
    var entries = [Entry]()
    var witnesses = [String: Witness]()
    var seenLinks = Set<FileID>()
    var details = [String: [Skip]]()
    var overflow = [String: Int]()
    let withinHome: Bool
    var parents = [FileID]()
    var cache: CacheSnapshot?

    init(root: URL, home: URL, target: String? = nil) {
        self.root = root
        self.home = home
        self.target = target
        // Starting above home adds ancestors that a branch recheck cannot attest.
        withinHome = root.path.utf8.elementsEqual(home.path.utf8)
            || root.path.utf8.starts(with: (home.path + "/").utf8)
    }

    func run(progress: (ProgressInfo) -> Void, cancelled: () -> Bool) throws -> Report {
        if cancelled() { throw CancellationError() }
        guard root.isFileURL, home.isFileURL, root.path.hasPrefix("/"), !root.path.utf8.contains(0)
        else { throw ScanFailure("请选择本地文件夹") }
        for part in (root.path as NSString).pathComponents {
            guard part != ".", part != "..", Policy.exclude(part.lowercased()) == nil
            else { throw ScanFailure("所选路径已排除或不受支持") }
        }
        let info = try metadata(at: AT_FDCWD, name: root.path)
        device = info.st_dev
        let fd = try openDirectory(at: AT_FDCWD, name: root.path, expected: info)
        defer { close(fd) }
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0, (volume.f_flags & UInt32(MNT_LOCAL)) != 0
        else { throw ScanFailure("请选择本地磁盘上的文件夹") }
        let parent = try ancestors(cancelled: cancelled)
        _ = try directory(fd: fd, path: root.path, info: info, parent: parent, depth: 0,
                          progress: progress, cancelled: cancelled)
        if cancelled() { throw CancellationError() }
        progress(ProgressInfo(path: root.path, visitedCount: visited, allocatedBytes: allocated))
        func priority(_ reason: String) -> Int {
            reason.hasPrefix("无法") || reason.hasPrefix("无权") ? 0 : 1
        }
        var skips = [Skip]()
        for reason in details.keys.sorted(by: { (priority($0), $0) < (priority($1), $1) }) {
            skips.append(contentsOf: details[reason] ?? [])
            if let count = overflow[reason] {
                skips.append(Skip(path: root.path, reason: "其他位置 · " + reason, count: count))
            }
        }
        return Report(root: root, home: home, entries: entries, allocatedBytes: allocated,
                      visitedCount: visited, skipped: skips, omittedCount: omitted, witnesses: witnesses)
    }

    // Entering a subfolder directly must inherit the same policy as scanning from home.
    private func ancestors(cancelled: () -> Bool) throws -> Scope {
        guard let parts = relativeComponents(root.path, under: home.path) else { return Scope() }
        var path = home.path
        var parent = Scope()
        for component in parts {
            let info = try metadata(at: AT_FDCWD, name: path)
            guard info.st_dev == device else { return Scope() }
            let fd = try openDirectory(at: AT_FDCWD, name: path, expected: info)
            defer { close(fd) }
            let names = try readNames(fd, cancelled: cancelled)
            parent = classify(fd: fd, path: path, names: names, parent: parent)
            parents.append(FileID(info))
            path += "/" + component
        }
        return parent
    }

    private func classify(fd: Int32, path: String, names: [String], parent: Scope) -> Scope {
        if path == home.path { return Scope(kind: .ordinary) }
        let raw = (path as NSString).lastPathComponent
        let name = raw.lowercased()
        let base = Policy.personal.contains(raw) && path == home.path + "/" + raw
        let personal = base || parent.personal
        let project = parent.kind == .ordinary && Policy.isProject(names, detectLooseCode: personal && !base)
        let managed = personal && !base && parent.kind != .protected && Policy.hasManagedContents(names)
        var kind = Policy.directory(name, parent: parent.kind, project: project, managed: managed)
        if kind == .ordinary && !personal { kind = .protected }
        var build = parent.swiftBuild
        if personal && kind == .project && names.contains("Package.swift"),
           let manifest = try? metadata(at: fd, name: "Package.swift"),
           manifest.st_dev == device && manifest.st_mode & S_IFMT == S_IFREG {
            build = path + "/.build"
        }
        return Scope(kind: kind, personal: personal, swiftBuild: build, projectRoot: project)
    }

    private func isOutput(_ path: String, parent: Scope) -> Bool {
        if let build = parent.swiftBuild, let parts = relativeComponents(path, under: build) {
            return parts.count == 2 && ["arm64-apple-macosx", "x86_64-apple-macosx"].contains(parts[0])
                && ["debug", "release"].contains(parts[1])
        }
        let derived = home.path + "/Library/Developer/Xcode/DerivedData"
        guard let parts = relativeComponents(path, under: derived) else { return false }
        return parts.count == 3 && !Policy.protectedFolder(parts[0].lowercased()) && parts[0].contains("-")
            && parts[1] == "Build" && parts[2] == "Intermediates.noindex"
    }

    private func directory(
        fd: Int32, path: String, info: stat, parent: Scope, depth: Int,
        progress: (ProgressInfo) -> Void, cancelled: () -> Bool
    ) throws -> Totals {
        let names = try readNames(fd, cancelled: cancelled)
        let scope = classify(fd: fd, path: path, names: names, parent: parent)
        let candidate = depth > 0 && cache == nil && isOutput(path, parent: parent)
        if candidate { cache = CacheSnapshot() }
        if let cache {
            let name = (path as NSString).lastPathComponent.lowercased()
            if scope.kind == .model || scope.kind == .trash || Policy.isProject(names, detectLooseCode: true)
                || Policy.protectedFolder(name) || Policy.hasManagedContents(names) {
                cache.valid = false
            }
            if !candidate { cache.include(path, info) }
        }
        var totals = Totals()
        parents.append(FileID(info))
        for name in names {
            if cancelled() { throw CancellationError() }
            if depth == 0, let target, name != target { continue }
            visited += 1
            if visited == 1 || (visited & 127) == 0 {
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= nextUpdate {
                    progress(ProgressInfo(path: path, visitedCount: visited, allocatedBytes: allocated))
                    nextUpdate = now + 120_000_000
                }
            }
            let lower = name.lowercased()
            let child = (path == "/" ? "" : path) + "/" + name
            if cache?.valid == true && Policy.ambiguousForReview(name) { cache?.valid = false }
            do {
                if let reason = Policy.exclude(lower) { throw ScanFailure(reason) }
                let stat = try metadata(at: fd, name: name)
                guard stat.st_dev == device else { throw ScanFailure("其他磁盘或挂载点") }
                switch stat.st_mode & S_IFMT {
                case S_IFDIR:
                    let sub = try openDirectory(at: fd, name: name, expected: stat)
                    defer { close(sub) }
                    let value = try directory(fd: sub, path: child, info: stat, parent: scope, depth: depth + 1,
                                              progress: progress, cancelled: cancelled)
                    totals.add(value)
                case S_IFREG:
                    totals.add(try file(fd: fd, path: child, name: name, lower: lower,
                                    info: stat, scope: scope, depth: depth + 1))
                default: throw ScanFailure("特殊文件")
                }
            } catch let error as ScanFailure {
                skip(child, reason: error.description)
            }
        }
        parents.removeLast()
        if depth > 0 {
            let allowed = candidate && cache?.valid == true && cache?.hasArtifact == true
            let summary = Policy.isCacheSummary(path: path, home: home.path)
            let kind: Kind = candidate || summary ? .cache : scope.kind == .ordinary ? .protected : scope.kind
            if depth <= 4 || totals.large || candidate || summary || scope.projectRoot
                || kind == .model && parent.kind != .model || scope.kind == .ordinary {
                append(path: path, info: info, totals: totals, kind: kind, canTrash: allowed)
            } else { omitted += 1 }
        }
        if candidate { cache = nil }
        return totals
    }

    private func file(fd: Int32, path: String, name: String, lower: String, info: stat,
                      scope: Scope, depth: Int) throws -> Totals {
        // Most protected files require metadata only. Check effective access for
        // files eligible for reading or moving, and skip explicitly unreadable files.
        let checkAccess = cache != nil || scope.kind == .ordinary || info.st_mode & 0o444 == 0
        if checkAccess && faccessat(fd, name, R_OK, AT_SYMLINK_NOFOLLOW) != 0 {
            throw ScanFailure("无权读取文件")
        }
        let linked = info.st_nlink > 1
        let unique = !linked || seenLinks.insert(FileID(info)).inserted
        let totals = Totals(logical: info.st_size, allocated: unique ? info.st_blocks * 512 : 0)
        allocated += totals.allocated
        if let cache {
            if linked || !Policy.isBuildArtifact(lower) { cache.valid = false }
            cache.include(path, info)
        }
        if scope.kind != .ordinary && scope.kind != .model && depth > 2 && !totals.large && cache == nil
            && !Policy.modelExtensions.contains(Policy.ext(lower)) {
            omitted += 1
            return totals
        }
        let parent: Kind = !scope.personal && scope.kind == .ordinary ? .protected : scope.kind
        let kind = Policy.file(lower, parent: parent)
        let allowed = cache == nil && !linked && info.st_nlink == 1 &&
            [.ordinary, .media, .archive, .installer].contains(kind)
        if allowed || depth <= 2 || totals.large || (kind == .model && Policy.modelExtensions.contains(Policy.ext(lower))) {
            append(path: path, info: info, totals: totals, kind: kind, canTrash: allowed)
        } else { omitted += 1 }
        return totals
    }

    private func append(path: String, info: stat, totals: Totals, kind: Kind, canTrash eligible: Bool) {
        let ambiguous = eligible && Policy.ambiguousForReview(path)
        let canTrash = eligible && withinHome && !ambiguous
        let stamp = Stamp(info)
        let directory = (info.st_mode & S_IFMT) == S_IFDIR
        let reason: String
        if eligible && !withinHome { reason = "扫描范围超出主目录，仅供查看。可单独扫描主目录或其子文件夹。" }
        else if ambiguous { reason = "路径含换行或文字方向等控制字符，可能显示不完整，仅供查看。" }
        else if kind == .cache && !canTrash { reason = "开发工具目录或内容无法完整确认，仅供查看" }
        else if !directory && info.st_nlink > 1 { reason = "存在多个硬链接，占用只计一次" }
        else { reason = Policy.reason(kind) }
        let impact = !canTrash ? "仅查看和定位，不能在这里移走" :
            kind == .cache ? "再次构建时需要重新编译，可能需要下载依赖" : "可能是唯一副本，请先核对来源与备份"
        entries.append(Entry(path: path, identity: stamp.identity, isDirectory: directory,
                             logicalBytes: totals.logical, allocatedBytes: totals.allocated,
                             modified: stamp.date, kind: kind, canTrash: canTrash, reason: reason, impact: impact))
        if canTrash {
            witnesses[path] = Witness(parents: parents, item: stamp, descendants: cache?.members ?? [:])
        }
    }

    private func skip(_ path: String, reason: String) {
        cache?.valid = false
        if details[reason, default: []].count < Scanner.skipDetailsPerReason {
            details[reason, default: []].append(Skip(path: path, reason: reason, count: 1))
        } else { overflow[reason, default: 0] += 1 }
    }
}

// Path boundaries are bytes, not grapheme clusters. A leading combining mark in
// a child name must never hide its protected parent when scanning that child.
private func relativeComponents(_ path: String, under directory: String) -> [String]? {
    let prefix = (directory + "/").utf8
    guard path.utf8.starts(with: prefix) else { return nil }
    return path.utf8.dropFirst(prefix.count).split(separator: UInt8(ascii: "/")).map {
        String(decoding: $0, as: UTF8.self)
    }
}

// Directory descriptors pin every parent. Never dereference symlinks, including when
// a folder gets replaced between reading its metadata and opening it for enumeration.
private func metadata(at fd: Int32, name: String) throws -> stat {
    var value = stat()
    let flags = fd == AT_FDCWD ? AT_SYMLINK_NOFOLLOW_ANY : AT_SYMLINK_NOFOLLOW
    guard fstatat(fd, fd == AT_FDCWD ? physical(name) : name, &value, flags) == 0 else { throw ScanFailure.system }
    if value.st_mode & S_IFMT == S_IFLNK { throw ScanFailure("符号链接") }
    if value.st_flags & UInt32(SF_DATALESS) != 0 { throw ScanFailure("云端占位文件") }
    return value
}

private func openDirectory(at fd: Int32, name: String, expected: stat) throws -> Int32 {
    let dir = openat(fd, fd == AT_FDCWD ? physical(name) : name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard dir >= 0 else { throw ScanFailure.system }
    var current = stat()
    guard fstat(dir, &current) == 0, FileID(current) == FileID(expected),
          current.st_flags & UInt32(SF_DATALESS) == 0 else {
        close(dir)
        throw ScanFailure()
    }
    return dir
}

private func readNames(_ fd: Int32, cancelled: () -> Bool) throws -> [String] {
    let copy = dup(fd)
    guard copy >= 0 else { throw ScanFailure.system }
    guard let stream = fdopendir(copy) else {
        let error = ScanFailure.system
        close(copy)
        throw error
    }
    defer { closedir(stream) }
    var names = [String]()
    while true {
        errno = 0
        guard let entry = readdir(stream) else {
            if errno != 0 { throw ScanFailure.system }
            return names
        }
        if cancelled() { throw CancellationError() }
        let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1024) { String(validatingUTF8: $0) }
        }
        guard let name else { throw ScanFailure("无法解析文件名") }
        if name != "." && name != ".." { names.append(name) }
    }
}

// macOS shortens /private/var even in URL.resolvingSymlinksInPath(). Use the
// physical system prefix explicitly, without ever looking up a link target.
private func physical(_ name: String) -> String {
    name.hasPrefix("/var/") || name.hasPrefix("/tmp/") ? "/private" + name : name
}
