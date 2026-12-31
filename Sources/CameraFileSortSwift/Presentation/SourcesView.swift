import SwiftUI

struct SourcesView: ImportPanel {
    @EnvironmentObject var appState: AppState
    @Binding var managingDevices: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Importing from")
                    .font(.subheadline.weight(.semibold))
                Picker("Device", selection: $appState.settings.activeDeviceID) {
                    ForEach(appState.settings.availableDevices) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(appState.isImporting || appState.isScanning)
                .onChange(of: appState.settings.activeDeviceID) { _ in appState.saveSettings() }
                Button("Manage devices…") { managingDevices = true }
                    .buttonStyle(.link)
                    .disabled(appState.isImporting || appState.isScanning)
                if let id = appState.singleCardID {
                    Toggle("Remember device for this card", isOn: Binding(
                        get: { appState.settings.cardDevices?[id] == appState.settings.activeDeviceID },
                        set: { appState.rememberDevice($0) }
                    ))
                    .font(.caption)
                    .disabled(appState.isImporting || appState.isScanning)
                    .help("Use this device whenever this card mounts, overriding automatic detection.")
                }
                Text(appState.detectionMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    appState.refreshCards(redetect: true)
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(appState.isImporting || appState.isScanning)
                .help("Refresh sources and detect the camera")

                Button {
                    appState.chooseSource()
                } label: {
                    Label("Choose", systemImage: "folder.badge.plus")
                }
                .disabled(appState.isImporting || appState.isScanning)
                .help("Choose a source folder or drive")
            }
            .labelStyle(.iconOnly)

            Button {
                appState.scanMediaCounts()
            } label: {
                Label("Scan Media", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(appState.selectedCards.isEmpty || appState.isImporting || appState.isScanning)

            if appState.detectedCards.isEmpty {
                emptySourcesView
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(appState.detectedCards, id: \.path) { card in
                            sourceRow(for: card)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .frame(minHeight: 180, maxHeight: .infinity)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                summaryLine(label: "Available", value: "\(appState.detectedCards.count)")
                summaryLine(label: "Selected", value: "\(appState.selectedCards.count)")
                summaryLine(label: "Media", value: appState.settings.mediaSelection.displayName)
                summaryLine(label: "Last scan", value: appState.lastScanSummary)
            }
        }
        .padding(18)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    var emptySourcesView: some View {
        VStack(spacing: 10) {
            Image(systemName: "externaldrive.badge.questionmark")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(.secondary)
            Text("No camera cards detected")
                .font(.subheadline.weight(.semibold))
            Text("Mounted camera volumes and manually chosen folders will appear here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 160)
        .padding(14)
        .background(panelFill, in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
        .overlay(panelStroke)
    }

    func sourceRow(for card: URL) -> some View {
        let isSelected = appState.selectedCards.contains(card)
        return Button {
            toggleSelection(for: card)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? accentTint : .secondary)
                    .frame(width: 28, height: 28)
                    .background(
                        (isSelected ? accentTint.opacity(0.12) : Color.secondary.opacity(0.08)),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(card.lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(sourceSubtitle(for: card))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isSelected ? accentTint : .secondary.opacity(0.75))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(
                isSelected ? accentTint.opacity(0.08) : Color(nsColor: .windowBackgroundColor),
                in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
                    .stroke(isSelected ? accentTint.opacity(0.35) : Color.black.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(appState.isImporting || appState.isScanning)
    }

    func sourceSubtitle(for card: URL) -> String {
        if card.deletingLastPathComponent().path == "/Volumes" {
            return card.path
        }
        return "Mounted at \(card.path)"
    }

    func summaryLine(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.subheadline)
    }

    func toggleSelection(for card: URL) {
        if appState.selectedCards.contains(card) {
            appState.selectedCards.remove(card)
        } else {
            appState.selectedCards.insert(card)
        }
    }
}
