import SwiftUI
import AppKit
import PDFKit
import AVFoundation
import ReformCore

// MARK: - Design Tokens

enum ReformTheme {
    // Card geometry & concentric rounded corners: outer (26) - contentPadding (12) = inner (14)
    static let cardWidth: CGFloat = 392
    static let cardHeight: CGFloat = 436
    static let shadowInsetHorizontal: CGFloat = 20
    static let shadowInsetTop: CGFloat = 8
    static let shadowInsetBottom: CGFloat = 24
    static let panelWidth: CGFloat = cardWidth + shadowInsetHorizontal * 2
    static let panelHeight: CGFloat = cardHeight + shadowInsetTop + shadowInsetBottom

    static let panelCornerRadius: CGFloat = 26
    static let contentPadding: CGFloat = 12
    static let innerCardRadius: CGFloat = 14
    static let rowCornerRadius: CGFloat = 12
    static let tileCornerRadius: CGFloat = 11
    static let controlCornerRadius: CGFloat = 8
    static let thumbnailCornerRadius: CGFloat = 10

    static func panelBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.14) : .white
    }

    static func cardBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.19) : .white
    }

    static func dropZoneFill(for scheme: ColorScheme, isTargeted: Bool) -> Color {
        if isTargeted {
            return Color.accentColor.opacity(scheme == .dark ? 0.16 : 0.08)
        }
        return scheme == .dark ? Color(white: 0.17) : Color(red: 0.992, green: 0.994, blue: 0.999)
    }

    static func hairline(for scheme: ColorScheme, alpha: Double = 0.07) -> Color {
        scheme == .dark ? Color.white.opacity(alpha * 1.45) : Color.black.opacity(alpha)
    }

    static func softShadowColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.045)
    }

    static func dividerColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055)
    }

    static func dashedBorderColor(for scheme: ColorScheme, isTargeted: Bool) -> Color {
        if isTargeted {
            return Color.accentColor
        }
        return scheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
    }
}

extension View {
    func reformCard(
        cornerRadius: CGFloat = ReformTheme.innerCardRadius,
        scheme: ColorScheme,
        elevated: Bool = true
    ) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(ReformTheme.cardBackground(for: scheme))
                    .shadow(
                        color: elevated ? ReformTheme.softShadowColor(for: scheme) : .clear,
                        radius: elevated ? 6 : 0,
                        x: 0,
                        y: elevated ? 2 : 0
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(ReformTheme.hairline(for: scheme, alpha: 0.075), lineWidth: 0.75)
            )
    }

    func reformControlSurface<S: InsettableShape>(shape: S, scheme: ColorScheme) -> some View {
        self
            .background(
                shape
                    .fill(ReformTheme.cardBackground(for: scheme))
                    .shadow(
                        color: ReformTheme.softShadowColor(for: scheme).opacity(0.75),
                        radius: 2.5,
                        x: 0,
                        y: 1
                    )
            )
            .overlay(
                shape
                    .strokeBorder(ReformTheme.hairline(for: scheme, alpha: 0.085), lineWidth: 0.75)
            )
    }
}

extension FormatCategory {
    var tintColor: Color {
        switch self {
        case .image: return Color(red: 0.16, green: 0.56, blue: 0.98)
        case .video: return Color(red: 0.58, green: 0.34, blue: 0.96)
        case .audio: return Color(red: 0.94, green: 0.34, blue: 0.54)
        case .animation: return Color(red: 0.11, green: 0.72, blue: 0.58)
        case .document: return Color(red: 0.95, green: 0.55, blue: 0.15)
        case .data: return Color(red: 0.22, green: 0.67, blue: 0.78)
        }
    }
}

extension FileFormat {
    var badgeColor: Color {
        category.tintColor
    }
}

struct FileThumbnailView: View {
    let item: DroppedItem
    let size: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @State private var thumbnail: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ReformTheme.thumbnailCornerRadius, style: .continuous)
        ZStack {
            shape
                .fill(item.detectedFormat.badgeColor.opacity(0.10))

            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(shape)
            } else {
                Image(systemName: item.detectedFormat.category.systemImage)
                    .font(.system(size: size * 0.42, weight: .medium))
                    .foregroundStyle(item.detectedFormat.badgeColor)
            }
        }
        .frame(width: size, height: size)
        .overlay(
            shape
                .strokeBorder(ReformTheme.hairline(for: colorScheme, alpha: 0.06), lineWidth: 0.5)
        )
        .task(id: item.id) {
            thumbnail = await loadThumbnail(for: item, targetPx: size * 2)
        }
    }

    private func loadThumbnail(for item: DroppedItem, targetPx: CGFloat) async -> NSImage? {
        switch item.detectedFormat.category {
        case .image:
            if item.detectedFormat == .svg {
                return NSWorkspace.shared.icon(forFile: item.url.path)
            }
            if let img = NSImage(contentsOf: item.url) {
                return img
            }
            return NSWorkspace.shared.icon(forFile: item.url.path)

        case .video:
            let asset = AVURLAsset(url: item.url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: targetPx, height: targetPx)
            let time = CMTime(seconds: min(1.0, (item.duration ?? 0) * 0.15), preferredTimescale: 600)
            if let cg = try? await gen.image(at: time).image {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            return NSWorkspace.shared.icon(forFile: item.url.path)

        case .document where item.detectedFormat == .pdf:
            if let doc = PDFDocument(url: item.url),
               let page = doc.page(at: 0) {
                return page.thumbnail(of: NSSize(width: targetPx, height: targetPx), for: .mediaBox)
            }
            return NSWorkspace.shared.icon(forFile: item.url.path)

        default:
            return NSWorkspace.shared.icon(forFile: item.url.path)
        }
    }
}

struct FormatPillBadge: View {
    let format: FileFormat
    var animated: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Text(format.shortName)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
            if animated {
                Text("ANIM")
                    .font(.system(size: 8.5, weight: .bold))
                    .padding(.horizontal, 3.5)
                    .padding(.vertical, 1)
                    .background(format.badgeColor.opacity(0.18))
                    .clipShape(Capsule())
            }
        }
        .foregroundStyle(format.badgeColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(format.badgeColor.opacity(0.10))
        .clipShape(Capsule())
        .overlay(
            Capsule().strokeBorder(format.badgeColor.opacity(0.20), lineWidth: 0.5)
        )
    }
}
