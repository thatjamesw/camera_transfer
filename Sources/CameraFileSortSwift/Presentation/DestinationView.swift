import SwiftUI

struct DestinationView: ImportPanel {
    @EnvironmentObject var appState: AppState
    @Binding var datePatternDraft: String
    @Binding var importOptionsExpanded: Bool

    private func sanitizeDatePattern(_ input: String) -> String {
        let allowed = Set("dmyDMY-_")
        let filtered = input.filter { allowed.contains($0) }
        return filtered.replacingOccurrences(of: "m", with: "M")
            .replacingOccurrences(of: "D", with: "d")
            .replacingOccurrences(of: "Y", with: "y")
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            detailContent

            ScrollView {
                detailContent
            }
        }
    }

    var detailContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            destinationSection
                .disabled(appState.isImporting || appState.isScanning)
            outputPreviewSection
            DisclosureGroup("Import options", isExpanded: $importOptionsExpanded) {
                VStack(alignment: .leading, spacing: 18) {
                    organizationSection
                    transferSettingsSection
                }
                .padding(.top, 12)
            }
            .disabled(appState.isImporting || appState.isScanning)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    var destinationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionHeader("Import folder", systemImage: "folder")
                Spacer()
                Button(hasImportFolder ? "Change…" : "Choose folder…") {
                    appState.chooseDestination()
                }
                .buttonStyle(.bordered)
            }

            if hasImportFolder {
                Text(appState.settings.destinationRoot)
                    .font(.system(.subheadline, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if appState.destinationValid {
                    Text("Remembered for future imports.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Folder unavailable. Connect the drive or choose another folder.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Choose your kuva/import folder once. Device folders are created inside it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 4)
    }

    var hasImportFolder: Bool {
        !appState.settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var organizationSection: some View {
        setupSection(title: "Organization", systemImage: "rectangle.split.2x1") {
            VStack(alignment: .leading, spacing: 12) {
                formRow(title: "Layout") {
                    Picker("", selection: $appState.settings.destinationMode) {
                        ForEach(DestinationMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                formRow(title: "Date") {
                    Picker("", selection: $appState.settings.dateSource) {
                        ForEach(DateSource.allCases) { source in
                            Text(source.displayName).tag(source)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if appState.settings.dateSource != .none {
                    formRow(title: "Pattern") {
                        TextField("MMddyyyy", text: $datePatternDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 160, alignment: .leading)
                            .onChange(of: datePatternDraft) { newValue in
                                let cleaned = sanitizeDatePattern(newValue)
                                if cleaned != datePatternDraft {
                                    datePatternDraft = cleaned
                                }
                                appState.settings.importDateFormat = cleaned
                            }

                        Text(appState.importDatePreview())
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                if appState.settings.destinationMode == .custom {
                    HStack(spacing: 12) {
                        formRow(title: "Photo") {
                            TextField("photo", text: $appState.settings.photoFolderName)
                                .textFieldStyle(.roundedBorder)
                        }
                        formRow(title: "Video") {
                            TextField("video", text: $appState.settings.videoFolderName)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }

                if appState.settings.destinationMode == .same {
                    formRow(title: "Folder") {
                        TextField("media", text: $appState.settings.sameFolderName)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
        }
    }

    var outputPreviewSection: some View {
        setupSection(title: "Import to", systemImage: "arrow.triangle.branch") {
            VStack(alignment: .leading, spacing: 8) {
                Text(appState.settings.selectedDevice.name)
                    .font(.title3.weight(.semibold))
                Text("\(appState.settings.mediaSelection.displayName) · \(appState.settings.dateSource.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !hasImportFolder {
                    Text("Choose a destination folder to preview the transfer layout.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(panelFill, in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
                } else {
                    ForEach(DestinationPlanner(settings: appState.settings).previewPaths, id: \.self) { line in
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(accentTint)
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(panelFill, in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
                        .overlay(panelStroke)
                    }
                }
            }
        }
    }

    var transferSettingsSection: some View {
        setupSection(title: "Transfer", systemImage: "arrow.left.arrow.right") {
            VStack(alignment: .leading, spacing: 12) {
                formRow(title: "Media") {
                    Picker("", selection: $appState.settings.mediaSelection) {
                        ForEach(MediaSelection.allCases) { selection in
                            Text(selection.displayName).tag(selection)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                formRow(title: "Action") {
                    Picker("", selection: $appState.settings.action) {
                        ForEach(TransferAction.allCases) { action in
                            Text(action.rawValue.capitalized).tag(action)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                formRow(title: "Duplicates") {
                    Picker("", selection: $appState.settings.duplicatePolicy) {
                        ForEach(DuplicatePolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                HStack {
                    Toggle("Eject cards after transfer", isOn: $appState.settings.ejectAfter)
                    Spacer()
                    Button("Reset transfer defaults") {
                        appState.resetTransferDefaults()
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    func setupSection<Content: View>(title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(title, systemImage: systemImage)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panelFill, in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
        .overlay(panelStroke)
    }

    func sectionHeader(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accentTint)
                .frame(width: 18)
            Text(title)
                .font(.headline)
        }
    }

    func formRow<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)
            content()
        }
    }
}
