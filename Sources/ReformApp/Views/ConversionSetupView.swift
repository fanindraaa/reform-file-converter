import SwiftUI
import AppKit
import ReformCore

struct ConversionSetupView: View {
    @Bindable var coordinator: ConversionCoordinator
    let onChooseMore: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isDropTargeted = false

    var body: some View {
        let dropOverlayShape = RoundedRectangle(cornerRadius: ReformTheme.innerCardRadius, style: .continuous)

        VStack(spacing: 10) {
            sourceSummaryCard

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    if coordinator.hasMultipleCategories && !coordinator.commonTargetGroups.isEmpty {
                        Picker("", selection: $coordinator.forceCommonTargetForMixed) {
                            Text("By File Type").tag(false)
                            Text("Common Format").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                    }

                    if coordinator.isUnifiedMode {
                        unifiedTargetSection
                    } else {
                        mixedCategoriesSection
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 1)
            }

            optionsStrip

            convertButton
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
                coordinator.ingest(urls: urls)
            }
        )
    }

    // MARK: - Source Summary Card

    @ViewBuilder
    private var sourceSummaryCard: some View {
        if coordinator.items.count == 1, let item = coordinator.items.first {
            HStack(spacing: 11) {
                FileThumbnailView(item: item, size: 46)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.fileName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 6) {
                        Text("Current:")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        FormatPillBadge(format: item.detectedFormat, animated: item.isAnimated)
                    }

                    HStack(spacing: 6) {
                        Text(item.formattedSize)
                        if let meta = item.metadataSummary {
                            Text("·")
                            Text(meta)
                        }
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(10)
            .reformCard(cornerRadius: ReformTheme.innerCardRadius, scheme: colorScheme)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if let folder = coordinator.rootFolderURL {
                        Label(folder.lastPathComponent, systemImage: "folder.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("·")
                            .foregroundStyle(.secondary)
                    }
                    Text("\(coordinator.items.count) files")
                        .font(.system(size: 12, weight: .semibold))
                    Text("(\(coordinator.totalInputSizeFormatted))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button(action: onChooseMore) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 12.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Choose different files")
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        let counts = Dictionary(grouping: coordinator.items, by: \.detectedFormat)
                        ForEach(counts.keys.sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { fmt in
                            HStack(spacing: 3) {
                                Text("\(counts[fmt]?.count ?? 0)")
                                    .font(.system(size: 10, weight: .bold))
                                Text(fmt.compactLabel)
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(fmt.badgeColor)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(fmt.badgeColor.opacity(0.10))
                            .clipShape(Capsule())
                        }
                        if coordinator.skippedCount > 0 {
                            Text("\(coordinator.skippedCount) skipped")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                        }
                    }
                }

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 4) {
                        ForEach(coordinator.items) { item in
                            HStack(spacing: 6) {
                                Text(item.fileName)
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(item.detectedFormat.compactLabel)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(item.detectedFormat.badgeColor)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(item.detectedFormat.badgeColor.opacity(0.10))
                                    .clipShape(Capsule())

                                Button {
                                    coordinator.removeItem(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(maxHeight: 68)
            }
            .padding(10)
            .reformCard(cornerRadius: ReformTheme.innerCardRadius, scheme: colorScheme)
        }
    }

    // MARK: - Unified Target Picker

    private var unifiedTargetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Convert to")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if coordinator.settings.instantConvertOnFormatClick {
                    Text("Click converts immediately")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                } else {
                    Text("Double-click for instant convert")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }

            ForEach(coordinator.commonTargetGroups) { group in
                VStack(alignment: .leading, spacing: 5) {
                    if coordinator.commonTargetGroups.count > 1 {
                        Text(group.title.uppercased())
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .tracking(0.5)
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                        ForEach(group.formats) { format in
                            let isSelected = coordinator.selectedCommonTarget == format
                            FormatOptionButton(
                                format: format,
                                isSelected: isSelected,
                                onTap: {
                                    coordinator.selectedCommonTarget = format
                                    if coordinator.settings.instantConvertOnFormatClick {
                                        coordinator.startConversion()
                                    }
                                },
                                onDoubleClick: {
                                    coordinator.selectedCommonTarget = format
                                    coordinator.startConversion()
                                }
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Mixed Categories Picker

    private var mixedCategoriesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Mixed formats — pick target per type")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            ForEach(coordinator.categoryBuckets, id: \.category) { bucket in
                let formats = bucket.groups.flatMap(\.formats)
                let selected = coordinator.categoryTargets[bucket.category] ?? formats.first

                HStack {
                    Label("\(bucket.category.rawValue) (\(bucket.items.count))", systemImage: bucket.category.systemImage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(bucket.category.tintColor)

                    Spacer()

                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)

                    Menu {
                        ForEach(bucket.groups) { grp in
                            Section(grp.title) {
                                ForEach(grp.formats) { fmt in
                                    Button {
                                        coordinator.categoryTargets[bucket.category] = fmt
                                    } label: {
                                        if selected == fmt {
                                            Label(fmt.shortName, systemImage: "checkmark")
                                        } else {
                                            Text(fmt.shortName)
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(selected?.shortName ?? "Select")
                                .font(.system(size: 11.5, weight: .semibold))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .reformControlSurface(
                            shape: RoundedRectangle(cornerRadius: ReformTheme.controlCornerRadius, style: .continuous),
                            scheme: colorScheme
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .reformCard(cornerRadius: ReformTheme.rowCornerRadius, scheme: colorScheme, elevated: false)
            }
        }
    }

    // MARK: - Options Strip & CTA

    private var showsResizeOption: Bool {
        let cats = Set(coordinator.items.map(\.detectedFormat.category))
        return cats.contains(.image) || cats.contains(.video) || cats.contains(.animation)
    }

    private var showsMergePDFToggle: Bool {
        coordinator.isUnifiedMode && coordinator.selectedCommonTarget == .pdf && coordinator.allImagesInBatch
    }

    private var optionsStrip: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(QualityPreset.allCases) { preset in
                    Button {
                        coordinator.settings.quality = preset
                    } label: {
                        if coordinator.settings.quality == preset {
                            Label(preset.label, systemImage: "checkmark")
                        } else {
                            Text(preset.label)
                        }
                    }
                }
            } label: {
                compactPill(icon: "dial.medium", title: coordinator.settings.quality.label)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            if showsResizeOption {
                Menu {
                    ForEach(ResizeOption.allCases) { opt in
                        Button {
                            coordinator.settings.resize = opt
                        } label: {
                            if coordinator.settings.resize == opt {
                                Label(opt.label, systemImage: "checkmark")
                            } else {
                                Text(opt.label)
                            }
                        }
                    }
                } label: {
                    compactPill(
                        icon: "arrow.up.left.and.arrow.down.right",
                        title: coordinator.settings.resize == .original ? "Original" : coordinator.settings.resize.label
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if showsMergePDFToggle {
                Button {
                    coordinator.mergeImagesIntoPDF.toggle()
                } label: {
                    Text("Merge PDF")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(coordinator.mergeImagesIntoPDF ? Color.white : Color.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(coordinator.mergeImagesIntoPDF ? Color.accentColor : ReformTheme.cardBackground(for: colorScheme))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    coordinator.mergeImagesIntoPDF ? Color.accentColor : ReformTheme.hairline(for: colorScheme, alpha: 0.085),
                                    lineWidth: 0.75
                                )
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Menu {
                Button {
                    coordinator.settings.outputLocation = .sameAsSource
                } label: {
                    outputLabel("Same as source", selected: coordinator.settings.outputLocation == .sameAsSource)
                }
                Button {
                    coordinator.settings.outputLocation = .downloads
                } label: {
                    outputLabel("Downloads", selected: coordinator.settings.outputLocation == .downloads)
                }
                Button {
                    coordinator.settings.outputLocation = .desktop
                } label: {
                    outputLabel("Desktop", selected: coordinator.settings.outputLocation == .desktop)
                }
                Divider()
                Button("Choose Folder…") {
                    chooseOutputFolder()
                }
            } label: {
                compactPill(icon: "folder", title: coordinator.settings.outputLocation.displayName)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func outputLabel(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private func compactPill(icon: String, title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10))
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .reformControlSurface(shape: Capsule(), scheme: colorScheme)
    }

    private var convertButtonTitle: String {
        if coordinator.isUnifiedMode, let target = coordinator.selectedCommonTarget {
            if coordinator.items.count == 1 {
                return "Convert to \(target.compactLabel)"
            }
            if target == .pdf && coordinator.mergeImagesIntoPDF && coordinator.allImagesInBatch {
                return "Merge \(coordinator.items.count) Images to PDF"
            }
            return "Convert \(coordinator.items.count) Files to \(target.compactLabel)"
        }
        return "Convert \(coordinator.items.count) Files"
    }

    private var convertButton: some View {
        let isDisabled = coordinator.isUnifiedMode && coordinator.selectedCommonTarget == nil
        let shape = RoundedRectangle(cornerRadius: ReformTheme.innerCardRadius, style: .continuous)

        return Button {
            coordinator.startConversion()
        } label: {
            HStack(spacing: 6) {
                Spacer()
                Text(convertButtonTitle)
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 13.5))
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(.vertical, 11)
            .background(
                shape
                    .fill(isDisabled ? Color.accentColor.opacity(0.45) : Color.accentColor)
                    .shadow(
                        color: isDisabled ? .clear : Color.accentColor.opacity(0.24),
                        radius: 7,
                        x: 0,
                        y: 3
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Select Output Folder"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            coordinator.settings.outputLocation = .custom(url.path)
        }
    }
}

private struct FormatOptionButton: View {
    let format: FileFormat
    let isSelected: Bool
    let onTap: () -> Void
    let onDoubleClick: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ReformTheme.tileCornerRadius, style: .continuous)

        Button(action: onTap) {
            Text(format.compactLabel)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8.5)
                .background(
                    shape
                        .fill(
                            isSelected
                                ? Color.accentColor
                                : (isHovering
                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.06)
                                    : ReformTheme.cardBackground(for: colorScheme))
                        )
                        .shadow(
                            color: isSelected
                                ? Color.accentColor.opacity(0.26)
                                : ReformTheme.softShadowColor(for: colorScheme).opacity(0.75),
                            radius: isSelected ? 5 : 2.5,
                            x: 0,
                            y: isSelected ? 2 : 1
                        )
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .overlay(
                    shape
                        .strokeBorder(
                            isSelected
                                ? Color.accentColor
                                : (isHovering
                                    ? Color.accentColor.opacity(0.30)
                                    : ReformTheme.hairline(for: colorScheme, alpha: 0.085)),
                            lineWidth: 0.75
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                onDoubleClick()
            }
        )
        .help("\(format.shortName) — \(format.subtitle)")
    }
}
