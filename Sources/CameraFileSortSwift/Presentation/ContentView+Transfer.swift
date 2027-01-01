import SwiftUI

extension ContentView {
    private var importTint: Color { Color(red: 0.78, green: 0.09, blue: 0.22) }

    var transferPanel: some View {
        ViewThatFits(in: .vertical) {
            transferPanelContent(pinActionsToBottom: true)

            ScrollView {
                transferPanelContent(pinActionsToBottom: false)
            }
        }
    }

    func transferPanelContent(pinActionsToBottom: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                progressStat(title: "Status", value: statusHeadline)
                progressStat(title: "Files", value: appState.totalCount > 0 ? "\(appState.processedCount) / \(appState.totalCount)" : "Not started")
                progressStat(title: "Card", value: appState.currentCardName.isEmpty ? "None" : appState.currentCardName)
            }

            Divider()

            progressBlock(title: "Current card", value: appState.cardProgress)
            progressBlock(title: "Overall", value: appState.overallProgress)

            if appState.isImporting && !appState.currentCardName.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Average speed")
                        Spacer()
                        Text(appState.transferProgress.speedText).fontWeight(.semibold)
                    }
                    Text(appState.transferProgress.bytesText)
                    Text(appState.transferProgress.remainingText)
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .monospacedDigit()
                .help("Average logical bytes copied per second since copying began. The total adjusts as duplicates are skipped. Eject time is excluded.")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Current file")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(appState.currentFileName.isEmpty ? "No file in progress" : appState.currentFileName)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
            }

            if pinActionsToBottom {
                Spacer(minLength: 12)
            } else {
                Divider()
            }

            runActions
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: pinActionsToBottom ? .infinity : nil, alignment: .topLeading)
    }

    var runActions: some View {
        VStack(spacing: 10) {
            importAction(expanded: true)

            Button {
                appState.openDestination()
            } label: {
                Label("Open Destination", systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!canOpenDestination)
        }
    }

    var compactTransferBar: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(statusHeadline)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(statusTint)
                Text(compactRunDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(minWidth: 160, maxWidth: 260, alignment: .leading)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Overall")
                    Spacer()
                    Text(progressLabel(for: appState.overallProgress))
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                ProgressView(value: appState.overallProgress)
            }
            .frame(maxWidth: .infinity)

            Button {
                appState.openDestination()
            } label: {
                Label("Open Destination", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.bordered)
            .disabled(!canOpenDestination)

            importAction()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    func progressStat(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(panelFill, in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
        .overlay(panelStroke)
    }

    func progressBlock(title: String, value: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text(progressLabel(for: value))
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            ProgressView(value: value)
        }
    }

    var statusHeadline: String {
        if appState.isImporting { return appState.statusMessage }
        if appState.isScanning { return "Scanning" }
        if appState.statusMessage == "Scan failed" { return "Scan failed" }
        if appState.importCancelled { return "Cancelled" }
        if appState.importHadErrors { return "Needs attention" }
        if appState.processedCount > 0 && appState.processedCount == appState.totalCount {
            return "Complete"
        }
        return "Ready"
    }

    var compactRunDetail: String {
        if appState.isImporting {
            return appState.currentFileName.isEmpty ? "Processing \(appState.processedCount) of \(appState.totalCount)" : appState.currentFileName
        }
        if appState.totalCount > 0 {
            return "\(appState.processedCount) of \(appState.totalCount) files"
        }
        return appState.statusMessage
    }

    var statusTint: Color {
        if appState.isImporting {
            return accentTint
        }
        if appState.importHadErrors || appState.statusMessage == "Scan failed" { return .orange }
        if statusHeadline == "Complete" {
            return .green
        }
        return .secondary
    }

    func importAction(expanded: Bool = false) -> some View {
        let title = appState.isImporting
            ? (appState.canCancelImport ? "Cancel Import" : appState.statusMessage)
            : (expanded ? "Import Selected Media" : "Import")
        return Button {
            if appState.isImporting {
                appState.cancelImport()
            } else {
                appState.saveSettings()
                appState.startImport()
            }
        } label: {
            Label(title, systemImage: appState.isImporting ? "stop.circle" : "arrow.down.doc.fill")
                .frame(maxWidth: expanded ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .tint(importTint)
        .controlSize(expanded ? .large : .regular)
        .disabled(appState.isImporting ? !appState.canCancelImport : importButtonDisabled)
        .help(appState.isImporting ? "Stop safely. Completed transfers are kept." : importDisabledReason)
    }

    var importButtonDisabled: Bool {
        appState.isImporting || appState.isScanning || appState.selectedCards.isEmpty || !appState.destinationValid || appState.settings.destinationConfigurationError != nil
    }

    var canOpenDestination: Bool {
        !appState.isImporting &&
            appState.destinationValid &&
            !appState.settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var importDisabledReason: String {
        if appState.selectedCards.isEmpty {
            return "Select at least one source"
        }
        if appState.isScanning { return "Wait for the scan to finish" }
        if let error = appState.settings.destinationConfigurationError { return error }
        if !appState.destinationValid {
            return "Choose a valid destination"
        }
        return "Start importing selected media"
    }

    func progressLabel(for value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}
