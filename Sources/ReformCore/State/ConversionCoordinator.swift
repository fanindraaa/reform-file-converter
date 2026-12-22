import Foundation
import AppKit
import Observation

public enum CoordinatorPhase: Equatable, Sendable {
    case empty
    case scanning
    case ready
    case converting
    case completed
}

@MainActor
@Observable
public final class ConversionCoordinator {
    public let settings: ReformSettings

    public private(set) var phase: CoordinatorPhase = .empty
    public private(set) var items: [DroppedItem] = []
    public private(set) var rootFolderURL: URL?
    public private(set) var skippedCount: Int = 0
    public private(set) var noticeMessage: String?

    // Selection state in .ready phase
    public var selectedCommonTarget: FileFormat?
    public var categoryTargets: [FormatCategory: FileFormat] = [:]
    public var mergeImagesIntoPDF: Bool = false
    public var forceCommonTargetForMixed: Bool = false

    // Running / completed jobs
    public private(set) var jobs: [ConversionJob] = []

    private var activeTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0
    private var conversionGeneration = 0

    public init(settings: ReformSettings? = nil) {
        self.settings = settings ?? ReformSettings()
    }

    // MARK: - Computed Helpers

    public var hasMultipleCategories: Bool {
        categoryBuckets.count > 1
    }

    public var isUnifiedMode: Bool {
        if hasMultipleCategories {
            return forceCommonTargetForMixed && !commonTargetGroups.isEmpty
        }
        return !commonTargetGroups.isEmpty
    }

    public var commonTargetGroups: [TargetGroup] {
        ConversionRouter.commonTargetGroups(for: items)
    }

    public var categoryBuckets: [(category: FormatCategory, items: [DroppedItem], groups: [TargetGroup])] {
        let grouped = Dictionary(grouping: items, by: { $0.detectedFormat.category })
        let orderedCategories = FormatCategory.allCases.filter { grouped[$0] != nil }
        return orderedCategories.map { cat in
            let bucketItems = grouped[cat] ?? []
            let groups = ConversionRouter.commonTargetGroups(for: bucketItems)
            let fallbackGroups = groups.isEmpty ? (bucketItems.first.map { ConversionRouter.targetGroups(for: $0) } ?? []) : groups
            return (cat, bucketItems, fallbackGroups)
        }
    }

    public var allImagesInBatch: Bool {
        items.count > 1 && items.allSatisfy { $0.detectedFormat.category == .image }
    }

    public var totalInputSizeFormatted: String {
        let total = items.reduce(Int64(0)) { $0 + $1.fileSize }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    public var overallProgress: Double {
        guard !jobs.isEmpty else { return 0 }
        let sum = jobs.reduce(0.0) { $0 + $1.status.progressFraction }
        return sum / Double(jobs.count)
    }

    public var completedOutputURLs: [URL] {
        jobs.flatMap { job -> [URL] in
            if case .completed(let urls) = job.status { return urls }
            return []
        }
    }

    public var failedCount: Int {
        jobs.filter {
            if case .failed = $0.status { return true }
            return false
        }.count
    }

    public var succeededCount: Int {
        jobs.filter {
            if case .completed = $0.status { return true }
            return false
        }.count
    }

    public var totalBytesSaved: Int64 {
        jobs.reduce(0) { acc, job in
            guard case .completed = job.status, let out = job.outputSizeBytes else { return acc }
            return acc + (job.totalInputBytes - out)
        }
    }

    // MARK: - Actions

    public func ingest(urls: [URL]) {
        guard !urls.isEmpty else { return }
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        let generation = scanGeneration
        activeTask?.cancel()
        activeTask = nil
        conversionGeneration &+= 1
        noticeMessage = nil
        phase = .scanning

        scanTask = Task { [weak self] in
            let scanResult = await FolderScanner.scan(urls: urls)
            guard let self, !Task.isCancelled, generation == self.scanGeneration else { return }
            self.scanTask = nil

            if scanResult.items.isEmpty {
                self.items = []
                self.rootFolderURL = nil
                self.skippedCount = scanResult.skippedCount
                self.jobs = []
                self.phase = .empty
                self.noticeMessage = scanResult.skippedCount > 0
                    ? "No supported file formats found in the dropped selection."
                    : "Drop files or a folder to convert."
                return
            }

            self.items = scanResult.items
            self.rootFolderURL = scanResult.rootFolderURL
            self.skippedCount = scanResult.skippedCount
            self.mergeImagesIntoPDF = false
            self.forceCommonTargetForMixed = false
            self.jobs = []
            self.initializeDefaultTargets()
            self.phase = .ready
        }
    }

    public func addMore(urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard phase != .converting && phase != .scanning else { return }
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        let generation = scanGeneration
        scanTask = Task { [weak self] in
            let scanResult = await FolderScanner.scan(urls: urls)
            guard let self, !Task.isCancelled, generation == self.scanGeneration else { return }
            self.scanTask = nil
            let existingPaths = Set(self.items.map { $0.url.standardizedFileURL.path })
            let newItems = scanResult.items.filter { !existingPaths.contains($0.url.standardizedFileURL.path) }
            guard !newItems.isEmpty else { return }
            self.items.append(contentsOf: newItems)
            self.skippedCount += scanResult.skippedCount
            self.jobs = []
            self.initializeDefaultTargets()
            self.phase = .ready
        }
    }

    public func removeItem(_ item: DroppedItem) {
        items.removeAll { $0.id == item.id }
        if items.isEmpty {
            reset()
        } else {
            initializeDefaultTargets()
        }
    }

    public func reset() {
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        activeTask?.cancel()
        activeTask = nil
        conversionGeneration &+= 1
        items = []
        rootFolderURL = nil
        skippedCount = 0
        noticeMessage = nil
        selectedCommonTarget = nil
        categoryTargets = [:]
        mergeImagesIntoPDF = false
        forceCommonTargetForMixed = false
        jobs = []
        phase = .empty
    }

    public func startConversion() {
        guard !items.isEmpty else { return }
        // Ignore re-entrant starts (double-click, Return, instant-convert) while a batch is running.
        guard phase != .converting && phase != .scanning else { return }
        activeTask?.cancel()
        conversionGeneration &+= 1
        let generation = conversionGeneration

        // Build job list
        var plannedJobs: [ConversionJob] = []
        if isUnifiedMode, let target = selectedCommonTarget {
            if target == .pdf && mergeImagesIntoPDF && allImagesInBatch {
                plannedJobs.append(ConversionJob(sourceItems: items, targetFormat: .pdf))
            } else {
                for item in items {
                    plannedJobs.append(ConversionJob(sourceItems: [item], targetFormat: target))
                }
            }
        } else {
            for item in items {
                let target = categoryTargets[item.detectedFormat.category]
                    ?? ConversionRouter.recommendedDefaultTarget(for: item)
                    ?? ConversionRouter.allTargets(for: item).first
                if let target {
                    plannedJobs.append(ConversionJob(sourceItems: [item], targetFormat: target))
                }
            }
        }

        guard !plannedJobs.isEmpty else { return }
        jobs = plannedJobs
        phase = .converting

        let options = settings.makeConversionOptions(
            mergeImagesIntoPDF: mergeImagesIntoPDF && allImagesInBatch,
            rootInputFolderURL: rootFolderURL
        )

        activeTask = Task { [weak self] in
            guard let self else { return }
            let jobCount = self.jobs.count
            for index in 0..<jobCount {
                guard generation == self.conversionGeneration else { return }
                if Task.isCancelled {
                    self.jobs[index].status = .cancelled
                    continue
                }

                let job = self.jobs[index]
                self.jobs[index].status = .running(progress: 0.02, detail: "Starting…")

                do {
                    let outputs = try await ConversionRouter.execute(job: job, options: options) { [weak self] frac, detail in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  generation == self.conversionGeneration,
                                  index < self.jobs.count else { return }
                            if case .running = self.jobs[index].status {
                                self.jobs[index].status = .running(progress: frac, detail: detail)
                            }
                        }
                    }

                    guard generation == self.conversionGeneration else { return }
                    let outBytes = outputs.reduce(Int64(0)) { acc, url in
                        let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                        return acc + sz
                    }
                    self.jobs[index].outputSizeBytes = outBytes
                    self.jobs[index].status = .completed(outputs: outputs)
                } catch is CancellationError {
                    guard generation == self.conversionGeneration else { return }
                    self.jobs[index].status = .cancelled
                } catch let err as ConversionError where err == .cancelled {
                    guard generation == self.conversionGeneration else { return }
                    self.jobs[index].status = .cancelled
                } catch {
                    guard generation == self.conversionGeneration else { return }
                    self.jobs[index].status = .failed(message: error.localizedDescription)
                }
            }

            guard generation == self.conversionGeneration else { return }
            self.activeTask = nil
            self.phase = .completed

            if self.settings.revealInFinderAfterSingleConvert,
               self.jobs.count == 1,
               let firstOut = self.completedOutputURLs.first {
                NSWorkspace.shared.activateFileViewerSelecting([firstOut])
            }
        }
    }

    public func cancelConversion() {
        activeTask?.cancel()
        activeTask = nil
        conversionGeneration &+= 1
        for idx in jobs.indices where !jobs[idx].status.isTerminal {
            jobs[idx].status = .cancelled
        }
        phase = .completed
    }

    public func revealOutputsInFinder() {
        let urls = completedOutputURLs
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    public func copyFirstOutputToPasteboard() {
        let urls = completedOutputURLs
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

    // MARK: - Private

    private func initializeDefaultTargets() {
        let common = commonTargetGroups.flatMap(\.formats)
        if !common.isEmpty {
            if let current = selectedCommonTarget, common.contains(current) {
                // Keep existing selection
            } else if let first = items.first,
                      let rec = ConversionRouter.recommendedDefaultTarget(for: first),
                      common.contains(rec) {
                selectedCommonTarget = rec
            } else {
                selectedCommonTarget = common.first
            }
        } else {
            selectedCommonTarget = nil
        }

        var nextBuckets: [FormatCategory: FileFormat] = [:]
        for bucket in categoryBuckets {
            let available = bucket.groups.flatMap(\.formats)
            if let existing = categoryTargets[bucket.category], available.contains(existing) {
                nextBuckets[bucket.category] = existing
            } else if let firstItem = bucket.items.first,
                      let rec = ConversionRouter.recommendedDefaultTarget(for: firstItem),
                      available.contains(rec) {
                nextBuckets[bucket.category] = rec
            } else {
                nextBuckets[bucket.category] = available.first
            }
        }
        categoryTargets = nextBuckets
    }
}

private extension ConversionError {
    static func == (lhs: ConversionError, rhs: ConversionError) -> Bool {
        switch (lhs, rhs) {
        case (.cancelled, .cancelled): return true
        default: return false
        }
    }
}
