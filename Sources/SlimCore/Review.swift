import Foundation

public struct ReviewProgress: Sendable {
    public let path: String
    public let completed: Int
    public let total: Int
}

struct ProgressMeter {
    let total: Int
    private var nextUpdate: UInt64 = 0

    init(total: Int) { self.total = total }

    mutating func update(_ path: String, _ completed: Int, _ send: (ReviewProgress) -> Void) {
        let now = DispatchTime.now().uptimeNanoseconds
        if now >= nextUpdate || completed == total {
            send(ReviewProgress(path: path, completed: completed, total: total))
            nextUpdate = now + 120_000_000
        }
    }
}

public struct Outcome: Identifiable, Sendable {
    /// Original path, including when the system could not supply a new location.
    public let id: String
    public let trashURL: URL?
    public let moved: Bool
    public let reason: String?
}

public struct Review: Sendable {
    // Two batches must never simultaneously rely on each other's selected keeper.
    private static let moving = NSLock()
    private let report: Report
    private let candidates: [String: Entry]
    private let pending: Set<Int64>
    private let incomplete: Set<Int64>
    private let groups: [[String]]
    private let membership: [String: Int]

    public init(report: Report, checked: DuplicateCheck? = nil) {
        self.report = report
        var candidates = [String: Entry]()
        var sizes = Set<Int64>()
        var repeated = Set<Int64>()
        for entry in report.entries where entry.canTrash {
            candidates[entry.id] = entry
            if !entry.isDirectory && !sizes.insert(entry.logicalBytes).inserted {
                repeated.insert(entry.logicalBytes)
            }
        }
        self.candidates = candidates
        let current = report.validCheck(checked)
        pending = current == nil ? repeated : []
        incomplete = current?.incompleteSizes ?? []
        groups = current?.groups ?? []
        var membership = [String: Int]()
        for (index, group) in groups.enumerated() {
            for id in group { membership[id] = index }
        }
        self.membership = membership
    }

    public func canSelect(_ id: String, selected: Set<String>) -> Bool {
        restriction(id, selected: selected) == nil
    }

    public func restriction(_ id: String, selected: Set<String>) -> String? {
        if let reason = unavailable(id) { return reason }
        if let index = membership[id], groups[index].count <= selected.count + 1,
           !groups[index].contains(where: { $0 != id && !selected.contains($0) }) {
            return "同组文件至少要保留一份"
        }
        return nil
    }

    private func unavailable(_ id: String) -> String? {
        guard let entry = candidates[id], entry.id.utf8.elementsEqual(id.utf8) else {
            return "不在本次扫描可处理的范围内"
        }
        if entry.isDirectory { return nil }
        if pending.contains(entry.logicalBytes) { return "存在同大小文件，请先核对重复文件" }
        if incomplete.contains(entry.logicalBytes) { return "同大小文件核对不完整，请查看跳过记录并重新扫描" }
        return nil
    }

    public func move(
        _ ids: Set<String>, progress: (ReviewProgress) -> Void = { _ in }, cancelled: () -> Bool = { false }
    ) -> [Outcome] {
        move(ids, progress: progress, cancelled: cancelled) { url in
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            return result as URL?
        }
    }

    func move(
        _ ids: Set<String>, progress: (ReviewProgress) -> Void = { _ in },
        cancelled: () -> Bool = { false }, trash: (URL) throws -> URL?
    ) -> [Outcome] {
        guard Self.moving.try() else {
            return ids.sorted().map { Outcome(id: $0, trashURL: nil, moved: false, reason: "其他批次正在移入废纸篓") }
        }
        defer { Self.moving.unlock() }
        var keepers = [Int: [String]]()
        for id in ids {
            if let group = membership[id], keepers[group] == nil {
                keepers[group] = groups[group].filter { !ids.contains($0) }
            }
        }
        var results = [Outcome]()
        var meter = ProgressMeter(total: ids.count)
        for id in ids.sorted() {
            meter.update(id, results.count, progress)
            do {
                if cancelled() { throw CancellationError() }
                if let reason = unavailable(id) { throw Blocked(reason) }
                guard let entry = candidates[id] else { throw Blocked("未知项目") }
                if let index = membership[id] {
                    try verifyKeeper(for: entry, among: keepers[index] ?? [], cancelled: cancelled)
                }
                try Scanner.revalidate(entry, in: report, cancelled: cancelled)
                if cancelled() { throw CancellationError() }
                let location = try Scanner.localOnly { try trash(entry.url) }
                results.append(Outcome(id: id, trashURL: location, moved: true,
                                       reason: location == nil ? "系统未返回废纸篓内的位置" : nil))
            } catch {
                let reason = error is CancellationError ? "已取消" : error.localizedDescription
                results.append(Outcome(id: id, trashURL: nil, moved: false, reason: reason))
            }
        }
        meter.update(report.root.path, results.count, progress)
        return results
    }

    private func verifyKeeper(for entry: Entry, among ids: [String], cancelled: () -> Bool) throws {
        guard !ids.isEmpty else { throw Blocked("同组文件至少要保留一份") }
        var failure = "内容不一致"
        for id in ids {
            guard let other = candidates[id] else { continue }
            do {
                guard try Duplicates.equal(entry, other, in: report, cancelled: cancelled) else { continue }
                try Scanner.revalidate(other, in: report, cancelled: cancelled)
                return
            } catch is CancellationError { throw CancellationError() }
            catch { failure = error.localizedDescription }
        }
        throw Blocked("无法确认保留副本（\(failure)）")
    }
}

private struct Blocked: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}
