import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers
import ReformCore

@MainActor
final class StatusBarController: NSObject {
    private let coordinator = ConversionCoordinator()
    private let statusItem: NSStatusItem
    private let panel: ReformFloatingPanel
    private let panelState = PanelUIState()

    private var globalMouseDownMonitor: Any?
    private var globalMouseUpMonitor: Any?
    private var mouseDownScreenPoint: NSPoint?
    private var observationTask: Task<Void, Never>?
    private var lastDisplayedPercent: Int?
    private lazy var menuBarFolderImage: NSImage = Self.makeMenuBarFolderImage()
    private let clipboardTempDirectory: URL = {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("reform-clipboard-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: base,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return base
    }()

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.panel = ReformFloatingPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: ReformTheme.panelWidth,
                height: ReformTheme.panelHeight
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        cleanupStaleClipboardTemps()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        setupStatusButton()
        setupPanel()
        startObservingCoordinator()
    }

    deinit {
        observationTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        if let m = globalMouseDownMonitor { NSEvent.removeMonitor(m) }
        if let m = globalMouseUpMonitor { NSEvent.removeMonitor(m) }
        try? FileManager.default.removeItem(at: clipboardTempDirectory)
    }

    @objc private func handleWillTerminate() {
        removeClipboardTemps()
    }

    // MARK: - Public

    func openAndIngest(urls: [URL]) {
        coordinator.ingest(urls: urls)
        showPanel()
    }

    func togglePanel() {
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    func showPanel() {
        positionPanelUnderStatusItem()
        panel.orderFrontRegardless()
        panel.makeKey()
        installOutsideClickMonitor()
    }

    func hidePanel() {
        panel.orderOut(nil)
        removeOutsideClickMonitor()
    }

    // MARK: - Setup

    private func setupStatusButton() {
        guard let button = statusItem.button else { return }
        updateStatusIcon(convertingProgress: nil)
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // Allow dragging files directly onto the menu bar icon!
        let dragOverlay = StatusItemDragOverlay(frame: button.bounds)
        dragOverlay.autoresizingMask = [.width, .height]
        dragOverlay.onDragEntered = { [weak self] in
            Task { @MainActor [weak self] in
                self?.showPanel()
            }
        }
        dragOverlay.onDropURLs = { [weak self] urls in
            Task { @MainActor [weak self] in
                self?.openAndIngest(urls: urls)
            }
        }
        button.addSubview(dragOverlay)
    }

    private func setupPanel() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Shadow is rendered in SwiftUI inside the transparent gutter to avoid macOS dark rim borders around rounded borderless windows.
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false

        let rootView = MainPopoverView(
            coordinator: coordinator,
            panelState: panelState,
            onChooseFiles: { [weak self] in self?.presentOpenPanel() },
            onPaste: { [weak self] in self?.pasteFromClipboard() },
            onClose: { [weak self] in self?.hidePanel() }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = NSRect(x: 0, y: 0, width: ReformTheme.panelWidth, height: ReformTheme.panelHeight)

        panel.contentView = hosting
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if self.panelState.showingSettings {
                self.panelState.showingSettings = false
            } else if self.coordinator.phase == .ready || self.coordinator.phase == .completed {
                self.coordinator.reset()
            } else {
                self.hidePanel()
            }
        }
        panel.onPasteShortcut = { [weak self] in
            self?.pasteFromClipboard()
        }
        panel.onOpenShortcut = { [weak self] in
            self?.presentOpenPanel()
        }
        panel.onReturnShortcut = { [weak self] in
            guard let self else { return }
            if self.coordinator.phase == .ready && !self.panelState.showingSettings {
                self.coordinator.startConversion()
            }
        }
    }

    private func startObservingCoordinator() {
        observationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.coordinator.phase == .converting {
                    self.updateStatusIcon(convertingProgress: self.coordinator.overallProgress)
                } else {
                    self.updateStatusIcon(convertingProgress: nil)
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func updateStatusIcon(convertingProgress: Double?) {
        guard let button = statusItem.button else { return }
        let nextPercent = convertingProgress.map { Int(($0 * 100).rounded()) }
        if button.image != nil && nextPercent == lastDisplayedPercent {
            return
        }
        lastDisplayedPercent = nextPercent

        button.image = menuBarFolderImage
        if let pct = nextPercent {
            button.title = " \(pct)%"
            button.imagePosition = .imageLeading
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
        }
    }

    private static func makeMenuBarFolderImage() -> NSImage {
        if let url = ToolLocator.resourceURL(named: "reform_icon", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            img.size = NSSize(width: 18, height: 18)
            img.isTemplate = false
            img.accessibilityDescription = "Reform"
            return img
        }
        if let appIcon = NSApp.applicationIconImage.copy() as? NSImage {
            appIcon.size = NSSize(width: 18, height: 18)
            appIcon.isTemplate = false
            appIcon.accessibilityDescription = "Reform"
            return appIcon
        }
        let fallback = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "Reform") ?? NSImage()
        fallback.isTemplate = true
        return fallback
    }

    // MARK: - Actions

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu()
            return
        }
        togglePanel()
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: panel.isVisible ? "Hide Reform" : "Open Reform", action: #selector(menuToggle), keyEquivalent: "")
        menu.addItem(withTitle: "Choose Files or Folder…", action: #selector(menuChooseFiles), keyEquivalent: "o")
        menu.addItem(withTitle: "Paste from Clipboard", action: #selector(menuPaste), keyEquivalent: "v")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(menuSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Reform", action: #selector(menuQuit), keyEquivalent: "q")
        for item in menu.items {
            item.target = self
        }
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuToggle() { togglePanel() }
    @objc private func menuChooseFiles() {
        showPanel()
        presentOpenPanel()
    }
    @objc private func menuPaste() {
        showPanel()
        pasteFromClipboard()
    }
    @objc private func menuSettings() {
        panelState.showingSettings = true
        showPanel()
    }
    @objc private func menuQuit() {
        removeClipboardTemps()
        NSApp.terminate(nil)
    }

    func presentOpenPanel() {
        let wasPinned = panelState.isPinned
        panelState.isPinned = true

        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = true
        openPanel.prompt = "Select"
        openPanel.message = "Choose files or a folder to convert with Reform"

        NSApp.activate(ignoringOtherApps: true)
        openPanel.begin { [weak self] response in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelState.isPinned = wasPinned
                if response == .OK && !openPanel.urls.isEmpty {
                    self.openAndIngest(urls: openPanel.urls)
                } else {
                    self.showPanel()
                }
            }
        }
    }

    func pasteFromClipboard() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            openAndIngest(urls: urls)
            return
        }

        // Support pasting an image directly from Clipboard (e.g. screenshot)!
        if let img = NSImage(pasteboard: pb),
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let name = "Clipboard_\(formatter.string(from: Date()))_\(UUID().uuidString.prefix(8)).png"
            let tmpURL = clipboardTempDirectory.appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(
                    at: clipboardTempDirectory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try png.write(to: tmpURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpURL.path)
                openAndIngest(urls: [tmpURL])
            } catch {
                // Ignore clipboard write errors
            }
        }
    }

    /// Removes clipboard screenshot folders left behind by earlier runs (older than 24h).
    private func cleanupStaleClipboardTemps() {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
        guard let entries = try? fm.contentsOfDirectory(
            at: tempRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for entry in entries
        where entry.lastPathComponent.hasPrefix("reform-clipboard-") && entry != clipboardTempDirectory {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
            if let modified, modified < cutoff {
                try? fm.removeItem(at: entry)
            }
        }
    }

    private func removeClipboardTemps() {
        try? FileManager.default.removeItem(at: clipboardTempDirectory)
    }

    // MARK: - Positioning & Outside Click

    private var visibleCardScreenFrame: NSRect {
        NSRect(
            x: panel.frame.origin.x + ReformTheme.shadowInsetHorizontal,
            y: panel.frame.origin.y + ReformTheme.shadowInsetBottom,
            width: ReformTheme.cardWidth,
            height: ReformTheme.cardHeight
        )
    }

    private func positionPanelUnderStatusItem() {
        guard let button = statusItem.button,
              let buttonWindow = button.window else { return }
        let buttonRectInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = buttonWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var cardOriginX = buttonRectInScreen.midX - ReformTheme.cardWidth / 2.0
        cardOriginX = max(screenFrame.minX + 8, min(cardOriginX, screenFrame.maxX - ReformTheme.cardWidth - 8))
        let cardOriginY = buttonRectInScreen.minY - ReformTheme.cardHeight - 6

        let originX = cardOriginX - ReformTheme.shadowInsetHorizontal
        let originY = cardOriginY - ReformTheme.shadowInsetBottom

        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()

        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.mouseDownScreenPoint = NSEvent.mouseLocation
            }
        }

        globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible else { return }
                if self.panelState.isPinned || self.coordinator.phase == .converting {
                    return
                }
                let upPoint = NSEvent.mouseLocation
                if self.visibleCardScreenFrame.contains(upPoint) {
                    return
                }
                // If user dragged > 8pt (e.g. starting/canceling a Finder drag), don't abruptly close on release unless it was a plain click
                if let down = self.mouseDownScreenPoint {
                    let dist = hypot(upPoint.x - down.x, upPoint.y - down.y)
                    if dist > 8 && event.type == .leftMouseUp {
                        return
                    }
                }
                self.hidePanel()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let m = globalMouseDownMonitor {
            NSEvent.removeMonitor(m)
            globalMouseDownMonitor = nil
        }
        if let m = globalMouseUpMonitor {
            NSEvent.removeMonitor(m)
            globalMouseUpMonitor = nil
        }
    }
}

@MainActor
@Observable
final class PanelUIState {
    var isPinned: Bool = false
    var showingSettings: Bool = false
}

// MARK: - Custom Non-Activating Floating Panel

private final class ReformFloatingPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onPasteShortcut: (() -> Void)?
    var onOpenShortcut: (() -> Void)?
    var onReturnShortcut: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Escape
            onEscape?()
            return
        }
        if flags.contains(.command), let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "v" {
                onPasteShortcut?()
                return
            }
            if chars == "o" {
                onOpenShortcut?()
                return
            }
            if chars == "\r" || event.keyCode == 36 {
                onReturnShortcut?()
                return
            }
        }
        if flags.isEmpty && event.keyCode == 36 {
            onReturnShortcut?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Drag-to-Menu-Bar-Icon Overlay

private final class StatusItemDragOverlay: NSView {
    var onDragEntered: (() -> Void)?
    var onDropURLs: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Let normal clicks pass straight through to NSStatusBarButton!
        nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        onDragEntered?()
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }

    private func extractFileURLs(from pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}
