import Foundation

public struct Query: Equatable, Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case folders = "目录排行", files = "全部文件", large = "大文件", recent = "近期大文件", old = "久未修改"
        case packages = "安装包与压缩包", duplicates = "重复文件", models = "模型"
        case projects = "项目与源码", cache = "开发缓存", protected = "受保护", trash = "废纸篓"
        case selected = "已勾选", skipped = "跳过记录"

        public var requiresSize: Bool { self == .large || self == .recent }
    }

    public enum Sort: String, CaseIterable, Sendable {
        case size = "占用最大", newest = "最近修改", oldest = "最早修改", name = "名称"
    }

    public var sort = Sort.size
    public var category: Category = .folders
    public var directory: String?
    public var search = ""
    public var filterSize = false
    public var filterAge = false
    public var minimumAgeDays = 90
    public var recentDays = 1
    public var largeBytes: Int64 = 100_000_000

    public init(category: Category = .folders) { self.category = category }

    public var hasFilters: Bool {
        !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || filterAge || filterSize
    }

    public var hasCustomFilters: Bool {
        hasFilters || (category.requiresSize && largeBytes != Query().largeBytes)
            || (category == .recent && recentDays != Query().recentDays)
            || (category == .old && minimumAgeDays != Query().minimumAgeDays)
    }

    public mutating func resetFilters() {
        let (location, order) = (directory, sort)
        self = Query(category: category)
        directory = location
        sort = order
    }
}

/// One ordered index per scan. Content checks overlay group membership without resorting.
public struct QueryIndex: Sendable {
    public let root: String
    public let byPath: [String: Entry]
    public private(set) var groupNumber = [String: Int]()
    private let ordered: [Entry]
    private var copies = [Entry]()

    public init(root: String, entries: [Entry], groups: [[String]] = []) {
        self.root = root
        ordered = entries.sorted(by: Self.larger)
        byPath = Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        setGroups(groups)
    }

    private static func larger(_ a: Entry, _ b: Entry) -> Bool {
        if a.allocatedBytes == b.allocatedBytes { return a.path < b.path }
        return a.allocatedBytes > b.allocatedBytes
    }

    /// A parent already includes its descendants. Never add both to a breakdown.
    public func largestChildren(of directory: String, limit: Int = 4) -> [Entry] {
        let prefix = directory == "/" ? "/" : directory + "/"
        return Array(ordered.lazy.filter { Self.isChild($0.path, of: prefix) }.prefix(max(0, limit)))
    }

    private static func isChild(_ path: String, of prefix: String) -> Bool {
        path.utf8.starts(with: prefix.utf8) && !path.utf8.dropFirst(prefix.utf8.count).contains(47)
    }

    public mutating func setGroups(_ groups: [[String]]) {
        groupNumber.removeAll()
        copies.removeAll()
        for (offset, paths) in groups.enumerated() {
            for path in paths {
                groupNumber[path] = offset + 1
                if let entry = byPath[path] { copies.append(entry) }
            }
        }
    }

    /// A directory normally lists immediate children. Searching or filtering also visits
    /// retained descendants. A trailing separator prevents e.g. Docs matching Docs-old.
    public func results(_ q: Query, now: Date = Date(), selected: Set<String> = [],
                        cancelled: () -> Bool = { false }) -> [Entry] {
        let term = q.search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let directory = q.directory ?? root
        let prefix = directory == "/" ? "/" : directory + "/"
        let direct = q.category == .folders && !q.hasFilters
        let cutoff = now.addingTimeInterval(-Double(q.minimumAgeDays) * 86400)
        let recentStart = now.addingTimeInterval(-Double(q.recentDays) * 86400)
        let filterSize = q.filterSize || q.category.requiresSize
        let source: [Entry]
        switch q.category {
        case .selected: source = selected.compactMap { byPath[$0] }
        case .duplicates: source = copies
        default: source = ordered
        }
        var result = [Entry]()
        for item in source {
            if cancelled() { return [] }
            if direct {
                guard Self.isChild(item.path, of: prefix) else { continue }
            } else if q.directory != nil {
                guard item.path.utf8.starts(with: prefix.utf8) else { continue }
            }
            if filterSize && item.allocatedBytes < q.largeBytes { continue }
            if (q.filterAge || q.category == .old) && item.modified > cutoff { continue }
            switch q.category {
            case .folders, .duplicates, .selected: break
            case .files, .large, .old: guard !item.isDirectory else { continue }
            case .recent:
                guard !item.isDirectory, item.modified >= recentStart, item.modified <= now else { continue }
            case .packages: guard item.kind == .installer || item.kind == .archive else { continue }
            case .models: guard item.kind == .model else { continue }
            case .projects: guard item.kind == .project else { continue }
            case .cache: guard item.kind == .cache else { continue }
            case .protected: guard item.kind == .protected else { continue }
            case .trash: guard item.kind == .trash else { continue }
            case .skipped: return []
            }
            if term.isEmpty || item.path.lowercased().contains(term) { result.append(item) }
        }
        // Keep duplicate groups contiguous. Scans already have a size index.
        if q.category == .duplicates || (q.sort == .size && q.category != .selected) { return result }
        do {
            try result.sort { a, b in
                if cancelled() { throw CancellationError() }
                switch q.sort {
                case .name:
                    let order = a.name.localizedStandardCompare(b.name)
                    if order != .orderedSame { return order == .orderedAscending }
                case .oldest, .newest:
                    if a.modified != b.modified {
                        return q.sort == .oldest ? a.modified < b.modified : a.modified > b.modified
                    }
                case .size: break
                }
                return Self.larger(a, b)
            }
            return result
        } catch { return [] }
    }
}
