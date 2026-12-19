import AppKit
import Observation
import SlimCore

struct Snapshot: Sendable {
    let report: Report
    let checked: DuplicateCheck?
    let review: Review
    let index: QueryIndex
    let largest: [Entry]
    let skipped: [Skip]
    let skipCount: Int
    let scannedAt: Date

    init(_ report: Report, _ checked: DuplicateCheck? = nil, reusing previous: Snapshot? = nil) {
        let checked = report.validCheck(checked)
        let previous = previous?.report.sessionID == report.sessionID ? previous : nil
        self.report = report
        self.checked = checked
        review = Review(report: report, checked: checked)
        var index = previous?.index ?? QueryIndex(root: report.root.path, entries: report.entries)
        index.setGroups(checked?.groups ?? [])
        self.index = index
        largest = previous?.largest ?? index.largestChildren(of: report.root.path)
        skipped = report.skipped + (checked?.skipped ?? [])
        skipCount = skipped.reduce(0) { $0 + $1.count }
        scannedAt = previous?.scannedAt ?? Date()
    }
}

struct Capacity {
    let total: Int64
    let free: Int64

    static func startup() -> Capacity? {
        let url = FileManager.default.homeDirectoryForCurrentUser
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity, total > 0
        else { return nil }
        return Capacity(total: Int64(total), free: Int64(min(max(0, free), total)))
    }
}

@MainActor @Observable
final class Store {
    enum Operation { case scan, check, move }
    enum PendingNavigation {
        case scan(URL, keepPrevious: Bool)
        case previousScan
    }
    private enum ReviewScope { case single(Entry), selection }
    let home: URL
    private(set) var root: URL
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        self.root = home
    }
    private(set) var snapshot: Snapshot?
    private(set) var operation: Operation?
    private(set) var stopping = false
    private(set) var progress = ""
    private(set) var progressPath = ""
    private(set) var selected = Set<String>()
    private(set) var selectedBytes: Int64 = 0
    private(set) var selectionLeaders = [Entry]()
    private(set) var outcomes = [Outcome]()
    private(set) var results = [Entry]()
    private(set) var directoryLeaders = [Entry]()
    private(set) var filtering = false
    var capacity = Capacity.startup()
    var message: String?
    var pendingNavigation: PendingNavigation?
    var choosingLocation = false
    var preview: URL?
    private var reviewScope: ReviewScope?
    var showReview: Bool { reviewScope != nil }
    var showReceipt = false
    var focused: String? {
        didSet { if oldValue != focused { preview = nil } }
    }
    var limit = 200
    var query = Query() {
        didSet { if oldValue != query { refresh() } }
    }

    private var history = [Query]()
    private typealias Navigation = (snapshot: Snapshot, query: Query, history: [Query])
    private var previous: Navigation?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var filterWork: Task<Void, Never>?

    var busy: Bool { operation != nil }
    var moving: Bool { operation == .move }
    var chartMatchesList: Bool {
        (query.category == .folders || query.category == .selected) && !query.hasFilters
            && query.sort == .size && !filtering
    }
    var canBack: Bool { !history.isEmpty || previous != nil }
    var selection: [Entry] {
        guard let index = snapshot?.index else { return [] }
        return selected.sorted().compactMap { index.byPath[$0] }
    }
    var reviewingSingle: Bool {
        if case .single = reviewScope { return true }
        return false
    }
    var reviewEntries: [Entry] {
        switch reviewScope {
        case .single(let item): return [item]
        case .selection: return selection
        case nil: return []
        }
    }
    var otherSelections: Int {
        guard case .single(let entry) = reviewScope else { return 0 }
        return selected.count - (selected.contains(entry.id) ? 1 : 0)
    }

    func chooseFolder() {
        guard !busy, !showReview, !showReceipt else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        panel.prompt = "只读扫描"
        if panel.runModal() == .OK, let url = panel.url { requestScan(url) }
    }

    func requestScan(_ url: URL, keepPrevious: Bool = false) {
        guard !busy, !showReview, !showReceipt, pendingNavigation == nil else { return }
        if !selected.isEmpty {
            pendingNavigation = .scan(url, keepPrevious: keepPrevious)
        } else {
            scan(url, keepPrevious: keepPrevious)
        }
    }

    func confirm(_ navigation: PendingNavigation) {
        pendingNavigation = nil
        switch navigation {
        case .scan(let url, let keepPrevious): scan(url, keepPrevious: keepPrevious)
        case .previousScan: restorePrevious()
        }
    }

    func scan(_ url: URL, keepPrevious: Bool = false) {
        guard !busy, !showReview, !showReceipt else { return }
        if keepPrevious, let snapshot { previous = (snapshot, query, history) }
        else if !keepPrevious { previous = nil }
        reset(url)
        let id = begin(.scan)
        work = Task.detached(priority: .userInitiated) {
            do {
                let report = try Scanner.scan(root: url, progress: { info in
                    Task { @MainActor in
                        self.update(id, "已检查 \(info.visitedCount.formatted()) 项 · 占用 \(sizeText(info.allocatedBytes))", info.path)
                    }
                }, cancelled: { Task.isCancelled })
                try Task.checkCancellation()
                let snapshot = Snapshot(report)
                await self.complete(id, snapshot)
            } catch { await self.fail(id, error) }
        }
    }

    // Also used when loading a completed report from a different scan scope.
    func load(report: Report, checked: DuplicateCheck? = nil) async {
        guard !busy, !showReview, !showReceipt else { return }
        previous = nil
        reset(report.root)
        let id = begin(.scan)
        let snapshot = await Task.detached { Snapshot(report, checked) }.value
        complete(id, snapshot)
        await waitForFilter()
    }

    func check() {
        guard let snapshot, !busy, !showReview, !showReceipt, snapshot.checked == nil else { return }
        let id = begin(.check)
        work = Task.detached(priority: .userInitiated) {
            do {
                let checked = try Duplicates.check(in: snapshot.report, progress: { info in
                    Task { @MainActor in self.update(id, info) }
                }, cancelled: { Task.isCancelled })
                try Task.checkCancellation()
                let result = Snapshot(snapshot.report, checked, reusing: snapshot)
                await self.complete(id, result)
            } catch { await self.fail(id, error) }
        }
    }

    private func complete(_ id: UUID, _ result: Snapshot) {
        guard id == generation, busy else { return }
        let checked = operation == .check
        operation = nil
        capacity = Capacity.startup()
        if checked { history.removeAll() }
        replaceSnapshot(result, query: checked ? Query(category: .duplicates) : query)
    }

    private func fail(_ id: UUID, _ error: Error) {
        guard id == generation, busy else { return }
        operation = nil
        message = "未能完成。\(error.localizedDescription)。请检查文件夹后重试。"
    }

    private func begin(_ operation: Operation) -> UUID {
        generation = UUID()
        self.operation = operation
        stopping = false
        progress = ""
        progressPath = ""
        preview = nil
        message = nil
        return generation
    }

    private func update(_ id: UUID, _ text: String, _ path: String) {
        guard id == generation, busy else { return }
        progress = text
        progressPath = path
    }

    private func update(_ id: UUID, _ info: ReviewProgress) {
        update(id, "\(info.completed.formatted()) / \(info.total.formatted()) 项", info.path)
    }

    func cancel() {
        guard busy else { return }
        work?.cancel()
        if moving {
            stopping = true
            return // Wait for the actual receipt, even if a system move was already underway.
        }
        generation = UUID()
        message = operation == .check ? "已取消重复核对，仍显示原扫描结果。" : "已取消扫描，未更改任何文件。"
        operation = nil
    }

    private func replaceSnapshot(_ next: Snapshot?, query updated: Query) {
        snapshot = next
        // A query change already refreshes via didSet, even when restoring history.
        if updated == query { refresh() }
        else { query = updated }
    }

    private func reset(_ url: URL, restoring saved: Navigation? = nil) {
        choosingLocation = false
        root = url
        clearSelection()
        history = saved?.history ?? []
        outcomes = []
        replaceSnapshot(saved?.snapshot, query: saved?.query ?? Query())
    }

    func change(_ category: Query.Category) {
        history.removeAll()
        query = Query(category: category)
        message = nil
    }

    func enter(_ entry: Entry) {
        guard entry.isDirectory, !busy else { return }
        history.append(query)
        var updated = Query()
        updated.directory = entry.path
        updated.sort = query.sort
        query = updated
    }

    func back() {
        guard !busy, !showReview, !showReceipt else { return }
        if let last = history.popLast() {
            query = last
        } else if previous != nil {
            if selected.isEmpty { restorePrevious() }
            else { pendingNavigation = .previousScan }
        }
    }

    private func restorePrevious() {
        guard !busy, !showReview, !showReceipt, let previous else { return }
        reset(previous.snapshot.report.root, restoring: previous)
        self.previous = nil
        message = "已返回上次扫描结果。文件有变化时，请重新扫描。"
    }

    private func refresh() {
        filterWork?.cancel()
        filtering = false
        results = []
        limit = 200
        focused = nil
        preview = nil
        guard let snapshot, query.category != .skipped else { return }
        filtering = true
        let request = query
        let ids = request.category == .selected ? selected : []
        let directory = request.category == .folders ? request.directory : nil
        filterWork = Task.detached(priority: .userInitiated) { [index = snapshot.index, now = snapshot.scannedAt] in
            if !request.search.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let matches = index.results(request, now: now, selected: ids, cancelled: { Task.isCancelled })
            guard !Task.isCancelled else { return }
            let leaders: [Entry]
            if let directory {
                leaders = request.hasFilters || request.sort != .size
                    ? index.largestChildren(of: directory) : Array(matches.prefix(4))
            } else { leaders = [] }
            await self.publish(matches, leaders: leaders)
        }
    }

    private func publish(_ matches: [Entry], leaders: [Entry]) {
        guard !Task.isCancelled else { return }
        results = matches
        directoryLeaders = leaders
        filtering = false
    }

    func waitForFilter() async { await filterWork?.value }

    func impact(_ entry: Entry) -> String {
        if entry.mayBePartialDownload {
            return "请在原应用中核对下载状态。不要移动正在下载的文件，以免中断下载。"
        }
        if snapshot?.index.groupNumber[entry.id] != nil {
            return "文件内容相同，访达标签、权限等信息可能不同。移走后，依赖这个路径的应用可能找不到文件。"
        }
        return entry.impact
    }

    func restriction(_ entry: Entry) -> String? {
        guard entry.canTrash else { return entry.explanation }
        guard let snapshot, snapshot.index.byPath[entry.id] == entry else {
            return "扫描结果已变化，请重新选择"
        }
        return snapshot.review.restriction(entry.id, selected: selected)
    }

    // Keep the chart independent of text filters. Updating a row must not sort the whole selection.
    private func includeInLeaders(_ entry: Entry) {
        let rank = selectionLeaders.firstIndex {
            $0.allocatedBytes == entry.allocatedBytes ? $0.path > entry.path : $0.allocatedBytes < entry.allocatedBytes
        } ?? selectionLeaders.count
        if rank < 4 {
            selectionLeaders.insert(entry, at: rank)
            if selectionLeaders.count > 4 { selectionLeaders.removeLast() }
        }
    }

    func toggle(_ entry: Entry) {
        guard !busy, !reviewingSingle, !showReceipt,
              let snapshot, snapshot.index.byPath[entry.id] == entry else { return }
        if selected.remove(entry.id) != nil {
            selectedBytes -= entry.allocatedBytes
            if selectionLeaders.contains(where: { $0.id == entry.id }) {
                selectionLeaders = []
                for id in selected {
                    if let item = snapshot.index.byPath[id] { includeInLeaders(item) }
                }
            }
            if query.category == .selected {
                if filtering { refresh() }
                else {
                    if focused == entry.id { focused = nil }
                    results.removeAll { $0.id == entry.id }
                }
            }
        } else if !showReview && snapshot.review.canSelect(entry.id, selected: selected) {
            selected.insert(entry.id)
            selectedBytes += entry.allocatedBytes
            includeInLeaders(entry)
            if query.category == .selected { refresh() }
        }
    }

    func clearSelection() {
        guard !moving, !reviewingSingle else { return }
        selected = []
        selectedBytes = 0
        selectionLeaders = []
        if query.category == .selected { refresh() }
    }

    func reviewSingle(_ entry: Entry) {
        guard !busy, !showReview, !showReceipt, restriction(entry) == nil else { return }
        preview = nil
        reviewScope = .single(entry)
    }

    func reviewSelection() {
        guard !busy, !showReview, !showReceipt, !selected.isEmpty, snapshot != nil else { return }
        preview = nil
        reviewScope = .selection
    }

    func cancelReview() {
        guard !moving else { return }
        reviewScope = nil
    }

    func move() {
        guard showReview, !busy, !showReceipt, let review = snapshot?.review else { return }
        // Freeze exactly what the sheet lists. Hidden selections must never join a single move.
        let ids = Set(reviewEntries.map(\.id))
        guard !ids.isEmpty else { return }
        let id = begin(.move)
        work = Task.detached(priority: .userInitiated) {
            let results = review.move(ids, progress: { info in
                Task { @MainActor in self.update(id, info) }
            }, cancelled: { Task.isCancelled })
            await self.finishMove(id, results)
        }
    }

    private func finishMove(_ id: UUID, _ results: [Outcome]) {
        guard id == generation, moving else { return }
        operation = nil
        reviewScope = nil
        previous = nil
        reset(root)
        outcomes = results
        showReceipt = true
        capacity = Capacity.startup()
        message = "处理已结束，请重新扫描以查看当前占用。"
    }

    func quickLook(_ entry: Entry) {
        guard !busy, !showReview, !showReceipt, entry.canPreview, let report = snapshot?.report else { return }
        let id = generation
        Task.detached {
            do {
                try Scanner.revalidate(entry, in: report)
                await MainActor.run {
                    guard self.generation == id, self.focused == entry.id, !self.showReview else { return }
                    self.preview = entry.url
                }
            } catch {
                await MainActor.run {
                    guard self.generation == id, self.focused == entry.id else { return }
                    self.message = "无法预览。\(error.localizedDescription)。请重新扫描。"
                }
            }
        }
    }
}

extension Entry {
    var canPreview: Bool { canTrash && !isDirectory && (kind == .ordinary || kind == .media) }
}
