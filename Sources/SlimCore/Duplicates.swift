import CryptoKit
import Darwin
import Foundation

/// Valid only for one completed scan. An incomplete size bucket cannot authorize moves.
public struct DuplicateCheck: Sendable {
    public let groups: [[String]]
    public let skipped: [Skip]
    let sessionID: UUID
    let incompleteSizes: Set<Int64>
}

public enum Duplicates {
    /// Strict convenience API. Use check for a partial result with individual diagnostics.
    public static func groups(in report: Report, cancelled: () -> Bool = { false }) throws -> [[String]] {
        let result = try check(in: report, cancelled: cancelled)
        if let first = result.skipped.first { throw ReadFailure(path: first.path, reason: first.reason) }
        return result.groups
    }

    public static func check(
        in report: Report, progress: (ReviewProgress) -> Void = { _ in },
        cancelled: () -> Bool = { false }
    ) throws -> DuplicateCheck {
        var buckets = [Int64: [Entry]]()
        for entry in report.entries where entry.canTrash && !entry.isDirectory {
            if cancelled() { throw CancellationError() }
            buckets[entry.logicalBytes, default: []].append(entry)
        }
        let repeated = buckets.filter { $0.value.count > 1 }.sorted { $0.key > $1.key }
        let total = repeated.reduce(0) { $0 + $1.value.count }
        var meter = ProgressMeter(total: total)
        var groups = [[String]]()
        var skipped = [Skip]()
        var incomplete = Set<Int64>()
        var completed = 0
        for (size, bucket) in repeated {
            do {
                let verified = try partition(bucket, in: report, cancelled: cancelled) { path, offset in
                    meter.update(path, completed + offset, progress)
                }
                groups.append(contentsOf: verified)
            } catch let failure as ReadFailure {
                incomplete.insert(size)
                skipped.append(Skip(path: failure.path, reason: failure.reason, count: 1))
                skipped.append(Skip(path: report.root.path, reason: "同为 \(size) 字节，整组暂缓处理", count: bucket.count - 1))
            }
            completed += bucket.count
        }
        if cancelled() { throw CancellationError() }
        meter.update(report.root.path, completed, progress)
        if cancelled() { throw CancellationError() }
        return DuplicateCheck(groups: groups, skipped: skipped, sessionID: report.sessionID, incompleteSizes: incomplete)
    }

    private static func partition(
        _ bucket: [Entry], in report: Report, cancelled: () -> Bool, progress: (String, Int) -> Void
    ) throws -> [[String]] {
        enum PrefixState { case first(Int), indexed }
        var prefixes = [SHA256.Digest: PrefixState]()
        var candidates = [SHA256.Digest: [Int]]()
        var classes = [[Entry]]()
        for (offset, entry) in bucket.enumerated() {
            progress(entry.path, offset)
            if cancelled() { throw CancellationError() }
            let key = try verified(entry, report, cancelled) { fd -> SHA256.Digest? in
                let bytes = try readBlock(fd, path: entry.path, count: Int(min(512, entry.logicalBytes)), cancelled: cancelled)
                let prefix = SHA256.hash(data: bytes)
                // A pair needs at most one exact comparison. Short files are already fully read.
                if bucket.count == 2 || bytes.count == entry.logicalBytes { return prefix }

                // Only hash the remainder when a prefix repeats. Reopen its first file once.
                switch prefixes[prefix] {
                case nil:
                    prefixes[prefix] = .first(classes.count)
                    return nil
                case .first(let index):
                    let first = classes[index][0]
                    let initial = try verified(first, report, cancelled) {
                        try digest($0, of: first, cancelled: cancelled)
                    }
                    candidates[initial, default: []].append(index)
                    prefixes[prefix] = .indexed
                case .indexed:
                    break
                }
                return try digest(fd, of: entry, prefix: bytes, cancelled: cancelled)
            }
            guard let key else {
                classes.append([entry])
                continue
            }
            // A digest can only narrow the search. Even small files must match byte for byte.
            var match: Int?
            for index in candidates[key] ?? [] {
                if try equal(entry, classes[index][0], in: report, cancelled: cancelled) {
                    match = index
                    break
                }
            }
            if let match {
                classes[match].append(entry)
            } else {
                candidates[key, default: []].append(classes.count)
                classes.append([entry])
            }
        }
        return classes.filter { $0.count > 1 }.map { $0.map(\.id) }
    }

    // Continue from the verified descriptor's current position after reading the prefix.
    static func digest(
        _ fd: Int32, of entry: Entry, prefix: Data = Data(), cancelled: () -> Bool
    ) throws -> SHA256.Digest {
        var hash = SHA256()
        hash.update(data: prefix)
        var remaining = entry.logicalBytes - Int64(prefix.count)
        while remaining > 0 {
            let length = Int(min(remaining, 256 * 1024))
            hash.update(data: try readBlock(fd, path: entry.path, count: length, cancelled: cancelled))
            remaining -= Int64(length)
        }
        return hash.finalize()
    }

    static func equal(_ file: Entry, _ other: Entry, in report: Report, cancelled: () -> Bool) throws -> Bool {
        guard file.identity != other.identity, file.logicalBytes == other.logicalBytes else { return false }
        return try verified(file, report, cancelled) { first in
            try verified(other, report, cancelled) { second in
                var remaining = file.logicalBytes
                while remaining > 0 {
                    let length = Int(min(remaining, 256 * 1024))
                    let left = try readBlock(first, path: file.path, count: length, cancelled: cancelled)
                    let right = try readBlock(second, path: other.path, count: length, cancelled: cancelled)
                    if left != right { return false }
                    remaining -= Int64(length)
                }
                return true
            }
        }
    }

    // Open and verify the same descriptor we read, then check its stamp again.
    private static func verified<T>(
        _ entry: Entry, _ report: Report, _ cancelled: () -> Bool, body: (Int32) throws -> T
    ) throws -> T {
        do {
            return try Scanner.localOnly {
                let handle = try Scanner.openVerified(entry, in: report, cancelled: cancelled)
                defer { try? handle.close() }
                let fd = handle.fileDescriptor
                let fork = fgetxattr(fd, "com.apple.ResourceFork", nil, 0, 0, 0)
                if fork > 0 { throw ReadFailure(path: entry.path, reason: "包含资源分支，未核对") }
                if fork < 0 && errno != ENOATTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let result = try body(fd)
                var info = stat()
                guard fstat(fd, &info) == 0, Stamp(info) == report.witnesses[entry.id]?.item else {
                    throw ReadFailure(path: entry.path, reason: "读取时文件已变化")
                }
                return result
            }
        } catch is CancellationError { throw CancellationError() }
        catch let failure as ReadFailure { throw failure }
        catch { throw ReadFailure(path: entry.path, reason: error.localizedDescription) }
    }

    private static func readBlock(_ fd: Int32, path: String, count: Int, cancelled: () -> Bool) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            var readCount = 0
            while readCount < count {
                if cancelled() { throw CancellationError() }
                let n = Darwin.read(fd, buffer.baseAddress!.advanced(by: readCount), count - readCount)
                if n == -1 && errno == EINTR { continue }
                guard n > 0 else {
                    let reason = n == 0 ? "文件提前结束" : String(cString: strerror(errno))
                    throw ReadFailure(path: path, reason: "无法完成读取（\(reason)）")
                }
                readCount += n
            }
        }
        return data
    }
}

private struct ReadFailure: LocalizedError {
    let path: String
    let reason: String
    var errorDescription: String? { "\(path) · \(reason)" }
}
