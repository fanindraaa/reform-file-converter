import SwiftUI
import AppKit
import ReformCore

struct DropZoneView: View {
    let coordinator: ConversionCoordinator
    let onChooseFiles: () -> Void
    let onPaste: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isDropTargeted = false

    private var hasPasteableContent: Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return true
        }
        return NSImage(pasteboard: pb) != nil
    }

    var body: some View {
        let zoneShape = RoundedRectangle(cornerRadius: ReformTheme.innerCardRadius, style: .continuous)

        VStack(spacing: 11) {
            ZStack {
                zoneShape
                    .fill(ReformTheme.dropZoneFill(for: colorScheme, isTargeted: isDropTargeted))
                    .shadow(
                        color: ReformTheme.softShadowColor(for: colorScheme).opacity(isDropTargeted ? 0.4 : 0.7),
                        radius: 6,
                        x: 0,
                        y: 2
                    )

                zoneShape
                    .strokeBorder(
                        ReformTheme.dashedBorderColor(for: colorScheme, isTargeted: isDropTargeted),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 1.75 : 1.15, dash: [6, 5])
                    )

                if coordinator.phase == .scanning {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("Inspecting dropped files…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.white.opacity(colorScheme == .dark ? 0.06 : 1.0))
                                .frame(width: 56, height: 56)
                                .shadow(
                                    color: Color.accentColor.opacity(isDropTargeted ? 0.24 : 0.12),
                                    radius: isDropTargeted ? 10 : 7,
                                    x: 0,
                                    y: 3
                                )
                                .overlay(
                                    Circle()
                                        .fill(
                                            LinearGradient(
                                                colors: [
                                                    Color.accentColor.opacity(isDropTargeted ? 0.20 : 0.11),
                                                    Color.accentColor.opacity(0.03)
                                                ],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                )
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.accentColor.opacity(isDropTargeted ? 0.30 : 0.12), lineWidth: 0.75)
                                )

                            Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "tray.and.arrow.down.fill")
                                .font(.system(size: 24, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .scaleEffect(isDropTargeted ? 1.10 : 1.0)
                                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isDropTargeted)
                        }

                        VStack(spacing: 4) {
                            Text(isDropTargeted ? "Release to inspect format" : "Drop files or a folder")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)

                            Text("Shows current format and lets you convert in one click")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                        }

                        HStack(spacing: 8) {
                            Button(action: onChooseFiles) {
                                Label("Choose Files…", systemImage: "folder")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color.accentColor)
                                            .shadow(color: Color.accentColor.opacity(0.24), radius: 5, x: 0, y: 2)
                                    )
                            }
                            .buttonStyle(.plain)

                            if hasPasteableContent {
                                Button(action: onPaste) {
                                    Label("Paste", systemImage: "doc.on.clipboard")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .reformControlSurface(
                                            shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                                            scheme: colorScheme
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 2)
                    }
                    .padding(18)
                }
            }
            .overlay(
                FileDropReceiver(isTargeted: $isDropTargeted) { urls in
                    coordinator.ingest(urls: urls)
                }
            )
            .animation(.easeInOut(duration: 0.15), value: isDropTargeted)

            if let notice = coordinator.noticeMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.20), lineWidth: 0.6)
                )
            }

            VStack(spacing: 2.5) {
                Text("PNG · JPG · AVIF · WebP · GIF · SVG · MP4 · MOV · WebM")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
                Text("WAV · MP3 · FLAC · Lottie · JSON · YAML · Word · PDF")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }
            .padding(.bottom, 1)
        }
    }
}
