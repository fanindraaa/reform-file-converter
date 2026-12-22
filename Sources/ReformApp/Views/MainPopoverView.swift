import SwiftUI
import AppKit
import ReformCore

struct MainPopoverView: View {
    let coordinator: ConversionCoordinator
    @Bindable var panelState: PanelUIState
    let onChooseFiles: () -> Void
    let onPaste: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: ReformTheme.panelCornerRadius, style: .continuous)

        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 14)
                .padding(.top, 13)
                .padding(.bottom, 10)

            Rectangle()
                .fill(ReformTheme.dividerColor(for: colorScheme))
                .frame(height: 1)
                .padding(.horizontal, 12)

            Group {
                if panelState.showingSettings {
                    SettingsView(settings: coordinator.settings) {
                        panelState.showingSettings = false
                    }
                } else {
                    switch coordinator.phase {
                    case .empty, .scanning:
                        DropZoneView(
                            coordinator: coordinator,
                            onChooseFiles: onChooseFiles,
                            onPaste: onPaste
                        )
                    case .ready:
                        ConversionSetupView(
                            coordinator: coordinator,
                            onChooseMore: onChooseFiles
                        )
                    case .converting, .completed:
                        ProgressAndResultsView(coordinator: coordinator)
                    }
                }
            }
            .padding(ReformTheme.contentPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: ReformTheme.cardWidth, height: ReformTheme.cardHeight)
        .background(ReformTheme.panelBackground(for: colorScheme))
        .clipShape(cardShape)
        .overlay {
            // No dark border in light mode; subtle rim in dark mode only for edge definition.
            if colorScheme == .dark {
                cardShape.strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
            }
        }
        .shadow(
            color: colorScheme == .dark ? Color.black.opacity(0.45) : Color.black.opacity(0.11),
            radius: 14,
            x: 0,
            y: 8
        )
        .shadow(
            color: colorScheme == .dark ? Color.black.opacity(0.25) : Color.black.opacity(0.045),
            radius: 3,
            x: 0,
            y: 1
        )
        .padding(.top, ReformTheme.shadowInsetTop)
        .padding(.horizontal, ReformTheme.shadowInsetHorizontal)
        .padding(.bottom, ReformTheme.shadowInsetBottom)
        .frame(width: ReformTheme.panelWidth, height: ReformTheme.panelHeight)
        .animation(.easeInOut(duration: 0.16), value: coordinator.phase)
        .animation(.easeInOut(duration: 0.16), value: panelState.showingSettings)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            if let iconURL = ToolLocator.resourceURL(named: "reform_icon", withExtension: "png"),
               let nsImage = NSImage(contentsOf: iconURL) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
                    .shadow(color: Color.accentColor.opacity(0.18), radius: 3, x: 0, y: 1.5)
            } else {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
            }

            Text("Reform")
                .font(.system(size: 14, weight: .semibold))

            if panelState.showingSettings {
                Text("Settings")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .reformControlSurface(shape: Capsule(), scheme: colorScheme)
            }

            Spacer()

            if !panelState.showingSettings && (coordinator.phase == .ready || coordinator.phase == .completed) {
                headerIconButton(
                    systemImage: "arrow.counterclockwise",
                    isActive: false,
                    help: "Clear & drop new files"
                ) {
                    coordinator.reset()
                }
            }

            headerIconButton(
                systemImage: panelState.isPinned ? "pin.fill" : "pin",
                isActive: panelState.isPinned,
                help: panelState.isPinned ? "Unpin popover" : "Pin popover open while dragging from Finder"
            ) {
                panelState.isPinned.toggle()
            }

            headerIconButton(
                systemImage: panelState.showingSettings ? "gearshape.fill" : "gearshape",
                isActive: panelState.showingSettings,
                help: "Settings"
            ) {
                panelState.showingSettings.toggle()
            }
        }
    }

    private func headerIconButton(
        systemImage: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .frame(width: 26, height: 26)
                .background {
                    if isActive {
                        Circle().fill(Color.accentColor.opacity(0.11))
                    } else {
                        Circle()
                            .fill(ReformTheme.cardBackground(for: colorScheme))
                            .shadow(color: ReformTheme.softShadowColor(for: colorScheme).opacity(0.75), radius: 2, x: 0, y: 1)
                    }
                }
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive ? Color.accentColor.opacity(0.22) : ReformTheme.hairline(for: colorScheme, alpha: 0.08),
                            lineWidth: 0.75
                        )
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
