import SwiftUI
import AppKit
import ReformCore

struct SettingsView: View {
    @Bindable var settings: ReformSettings
    let onDone: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 10) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 11) {
                    sectionCard(title: "Conversion Defaults") {
                        settingRow("Quality") {
                            Picker("", selection: $settings.quality) {
                                ForEach(QualityPreset.allCases) { p in
                                    Text(p.label).tag(p)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 126)
                        }

                        subtleDivider

                        settingRow("Resize") {
                            Picker("", selection: $settings.resize) {
                                ForEach(ResizeOption.allCases) { r in
                                    Text(r.label).tag(r)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 126)
                        }
                    }

                    sectionCard(title: "Output & Files") {
                        settingRow("Save to") {
                            Menu {
                                Button("Same as source") { settings.outputLocation = .sameAsSource }
                                Button("Downloads") { settings.outputLocation = .downloads }
                                Button("Desktop") { settings.outputLocation = .desktop }
                                Divider()
                                Button("Choose Custom Folder…") { chooseCustomFolder() }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(settings.outputLocation.displayName)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 9))
                                }
                                .font(.system(size: 11.5))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .reformControlSurface(
                                    shape: RoundedRectangle(cornerRadius: ReformTheme.controlCornerRadius, style: .continuous),
                                    scheme: colorScheme
                                )
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }

                        subtleDivider

                        settingRow("If file exists") {
                            Picker("", selection: $settings.conflictPolicy) {
                                ForEach(ConflictPolicy.allCases) { c in
                                    Text(c == .autoRename ? "Auto-rename" : "Replace").tag(c)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 126)
                        }

                        subtleDivider

                        Toggle("Preserve folder structure", isOn: $settings.preserveFolderStructure)
                            .font(.system(size: 12))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }

                    sectionCard(title: "Behavior") {
                        Toggle("1-click format converts immediately", isOn: $settings.instantConvertOnFormatClick)
                            .font(.system(size: 12))
                            .toggleStyle(.switch)
                            .controlSize(.mini)

                        subtleDivider

                        Toggle("Auto-reveal single output in Finder", isOn: $settings.revealInFinderAfterSingleConvert)
                            .font(.system(size: 12))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }

                    sectionCard(title: "Available Engines") {
                        HStack(spacing: 5) {
                            engineBadge("ImageIO", ok: true)
                            engineBadge("FFmpeg", ok: ToolLocator.url(for: .ffmpeg) != nil)
                            engineBadge("WebP", ok: ToolLocator.url(for: .cwebp) != nil)
                            engineBadge("Word/PDF", ok: ToolLocator.url(for: .textutil) != nil)
                            engineBadge("Lottie", ok: ToolLocator.resourceURL(named: "lottie.min", withExtension: "js") != nil)
                        }
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 1)
            }

            HStack {
                Button("Quit Reform", role: .destructive) {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)

                Spacer()

                Button(action: onDone) {
                    Text("Done")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.accentColor)
                                .shadow(color: Color.accentColor.opacity(0.22), radius: 5, x: 0, y: 2)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var subtleDivider: some View {
        Rectangle()
            .fill(ReformTheme.dividerColor(for: colorScheme))
            .frame(height: 1)
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.tertiary)
                .tracking(0.5)
                .padding(.leading, 4)

            VStack(alignment: .leading, spacing: 7) {
                content()
            }
            .padding(10)
            .reformCard(cornerRadius: ReformTheme.innerCardRadius, scheme: colorScheme)
        }
    }

    private func settingRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
            Spacer()
            control()
        }
    }

    private func engineBadge(_ name: String, ok: Bool) -> some View {
        HStack(spacing: 3.5) {
            Circle()
                .fill(ok ? Color.green : Color.orange)
                .frame(width: 5.5, height: 5.5)
            Text(name)
                .font(.system(size: 9.5, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 3)
        .reformControlSurface(shape: Capsule(), scheme: colorScheme)
    }

    private func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose Folder"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            settings.outputLocation = .custom(url.path)
        }
    }
}
