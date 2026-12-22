import SwiftUI
import AppKit
import ReformCore

struct ProgressAndResultsView: View {
    let coordinator: ConversionCoordinator

    @Environment(\.colorScheme) private var colorScheme
    @State private var isDropTargeted = false
    @State private var copiedFeedback = false

    private var isConverting: Bool {
        coordinator.phase == .converting
    }

    var body: some View {
        let dropOverlayShape = RoundedRectangle(cornerRadius: ReformTheme.innerCardRadius, style: .continuous)

        VStack(spacing: 11) {
            summaryBanner

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 6) {
                    ForEach(coordinator.jobs) { job in
                        jobRow(job)
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 1)
            }

            bottomActions
        }
        .overlay(
            dropOverlayShape
                .strokeBorder(Color.accentColor, lineWidth: isDropTargeted ? 2 : 0)
                .background(isDropTargeted ? Color.accentColor.opacity(0.06) : Color.clear)
                .clipShape(dropOverlayShape)
                .allowsHitTesting(false)
        )
        .overlay(
            FileDropReceiver(isTargeted: $isDropTargeted) { urls in
                if !isConverting {
                    coordinator.ingest(urls: urls)
                }
            }
        )
    }

    // MARK: - Summary Banner

    private var summaryBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if isConverting {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        let done = coordinator.jobs.filter { $0.status.isTerminal }.count
                        Text("Converting \(min(done + 1, coordinator.jobs.count)) of \(coordinator.jobs.count)…")
                            .font(.system(size: 13, weight: .semibold))
                        Text("\(Int((coordinator.overallProgress * 100).rounded()))% complete")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    let hasFailure = coordinator.failedCount > 0
                    let allFailed = coordinator.succeededCount == 0 && hasFailure
                    Image(systemName: allFailed ? "xmark.circle.fill" : (hasFailure ? "exclamationmark.circle.fill" : "checkmark.circle.fill"))
                        .font(.system(size: 20))
                        .foregroundStyle(allFailed ? .red : (hasFailure ? .orange : .green))

                    VStack(alignment: .leading, spacing: 2) {
                        if allFailed {
                            Text("Conversion failed")
                                .font(.system(size: 13, weight: .semibold))
                        } else if hasFailure {
                            Text("Converted \(coordinator.succeededCount) of \(coordinator.jobs.count) files")
                                .font(.system(size: 13, weight: .semibold))
                        } else {
                            Text(coordinator.jobs.count == 1 ? "Conversion complete" : "Converted \(coordinator.jobs.count) files")
                                .font(.system(size: 13, weight: .semibold))
                        }

                        if coordinator.succeededCount > 0 {
                            let saved = coordinator.totalBytesSaved
                            if saved > 1024 {
                                let formatted = ByteCountFormatter.string(fromByteCount: saved, countStyle: .file)
                                Text("Saved \(formatted) in total")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.green)
                            } else {
                                Text("Ready to reveal or drop more files")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Spacer()
            }

            if isConverting {
                ProgressView(value: coordinator.overallProgress)
                    .progressViewStyle(.linear)
            }
        }
        .padding(11)
        .reformCard(cornerRadius: ReformTheme.innerCardRadius, scheme: colorScheme)
    }

    // MARK: - Job Row

    private func jobRow(_ job: ConversionJob) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                statusGlyph(for: job.status)

                VStack(alignment: .leading, spacing: 2) {
                    Text(job.displayTitle)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 4) {
                        Text(job.primaryItem.detectedFormat.compactLabel)
                            .foregroundStyle(job.primaryItem.detectedFormat.badgeColor)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.tertiary)
                        Text(job.targetFormat.compactLabel)
                            .foregroundStyle(job.targetFormat.badgeColor)

                        if case .completed(let outs) = job.status {
                            if outs.count > 1 {
                                Text("· \(outs.count) files")
                                    .foregroundStyle(.secondary)
                            }
                            if let outBytes = job.outputSizeBytes {
                                let outFmt = ByteCountFormatter.string(fromByteCount: outBytes, countStyle: .file)
                                Text("· \(outFmt)")
                                    .foregroundStyle(.secondary)
                            }
                            if let delta = job.sizeDeltaPercentage, delta <= -5 {
                                Text("(\(delta)%)")
                                    .foregroundStyle(.green)
                            }
                        } else if case .running(_, let detail) = job.status, let detail {
                            Text("· \(detail)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                }

                Spacer()

                if case .completed(let outs) = job.status, !outs.isEmpty {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting(outs)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(5.5)
                            .reformControlSurface(
                                shape: RoundedRectangle(cornerRadius: ReformTheme.controlCornerRadius, style: .continuous),
                                scheme: colorScheme
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Reveal in Finder")
                }
            }

            if case .running(let prog, _) = job.status {
                ProgressView(value: prog)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
            } else if case .failed(let msg) = job.status {
                Text(msg)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .reformCard(cornerRadius: ReformTheme.rowCornerRadius, scheme: colorScheme, elevated: false)
    }

    @ViewBuilder
    private func statusGlyph(for status: JobStatus) -> some View {
        switch status {
        case .queued:
            Image(systemName: "clock")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
        case .running:
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.75)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.red)
        case .cancelled:
            Image(systemName: "minus.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Bottom Bar

    private var bottomActions: some View {
        let ctaShape = RoundedRectangle(cornerRadius: ReformTheme.innerCardRadius, style: .continuous)

        return HStack(spacing: 8) {
            if isConverting {
                Button {
                    coordinator.cancelConversion()
                } label: {
                    HStack {
                        Spacer()
                        Text("Cancel")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.red)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .reformControlSurface(shape: ctaShape, scheme: colorScheme)
                }
                .buttonStyle(.plain)
            } else {
                if !coordinator.completedOutputURLs.isEmpty {
                    Button {
                        coordinator.revealOutputsInFinder()
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10.5)
                            .background(
                                ctaShape
                                    .fill(Color.accentColor)
                                    .shadow(color: Color.accentColor.opacity(0.24), radius: 7, x: 0, y: 3)
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        coordinator.copyFirstOutputToPasteboard()
                        copiedFeedback = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                            copiedFeedback = false
                        }
                    } label: {
                        Label(copiedFeedback ? "Copied" : "Copy", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.vertical, 10.5)
                            .padding(.horizontal, 12)
                            .reformControlSurface(shape: ctaShape, scheme: colorScheme)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    coordinator.reset()
                } label: {
                    Text(coordinator.completedOutputURLs.isEmpty ? "Try Another" : "New")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: coordinator.completedOutputURLs.isEmpty ? .infinity : nil)
                        .padding(.vertical, 10.5)
                        .padding(.horizontal, 14)
                        .reformControlSurface(shape: ctaShape, scheme: colorScheme)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
