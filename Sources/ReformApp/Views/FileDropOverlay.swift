import SwiftUI
import AppKit

/// Reliable AppKit drag-and-drop receiver supporting multiple files and folders simultaneously.
struct FileDropReceiver: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let onDropURLs: ([URL]) -> Void

    func makeNSView(context: Context) -> DropAcceptingNSView {
        let view = DropAcceptingNSView()
        view.onTargetedChanged = { targeted in
            DispatchQueue.main.async {
                self.isTargeted = targeted
            }
        }
        view.onDropURLs = onDropURLs
        return view
    }

    func updateNSView(_ nsView: DropAcceptingNSView, context: Context) {
        nsView.onDropURLs = onDropURLs
    }
}

final class DropAcceptingNSView: NSView {
    var onTargetedChanged: ((Bool) -> Void)?
    var onDropURLs: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Transparent to normal mouse clicks so SwiftUI buttons underneath remain clickable
        nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = extractURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        onTargetedChanged?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = extractURLs(from: sender.draggingPasteboard)
        return urls.isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onTargetedChanged?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onTargetedChanged?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargetedChanged?(false)
        let urls = extractURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        DispatchQueue.main.async {
            self.onDropURLs?(urls)
        }
        return true
    }

    private func extractURLs(from pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}
