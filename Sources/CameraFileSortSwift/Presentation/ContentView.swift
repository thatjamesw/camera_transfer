import SwiftUI

struct ContentView: ImportPanel {
    @EnvironmentObject var appState: AppState
    @State private var datePatternDraft: String = ""
    @State private var importOptionsExpanded = false
    @State private var managingDevices = false
    @State private var showingImportReport = false

    private let headerFill = Color(red: 0.12, green: 0.14, blue: 0.18)
    private let surfaceTint = Color(red: 0.95, green: 0.97, blue: 0.98)
    private static let headerIcon: NSImage = {
        // Use the same artwork as the Dock, including its prepared macOS mask.
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            return icon
        }
        return NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: nil)!
    }()

    var body: some View {
        VStack(spacing: 0) {
            headerView

            GeometryReader { proxy in
                let compact = proxy.size.width < 980
                let sidebarWidth = min(max(proxy.size.width * 0.28, 260), 320)
                let runPanelWidth = min(max(proxy.size.width * 0.24, 260), 320)

                if compact {
                    VStack(spacing: 0) {
                        HStack(alignment: .top, spacing: 0) {
                            workflowSection(title: "Sources", systemImage: "externaldrive") {
                                SourcesView(managingDevices: $managingDevices)
                            }
                                .frame(width: sidebarWidth)

                            Divider()

                            workflowSection(title: "Destination", systemImage: "folder") {
                                DestinationView(datePatternDraft: $datePatternDraft, importOptionsExpanded: $importOptionsExpanded)
                            }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }

                        Divider()

                        compactTransferBar
                    }
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        workflowSection(title: "Sources", systemImage: "externaldrive") {
                            SourcesView(managingDevices: $managingDevices)
                        }
                            .frame(width: sidebarWidth)

                        Divider()

                        workflowSection(title: "Destination", systemImage: "folder") {
                            DestinationView(datePatternDraft: $datePatternDraft, importOptionsExpanded: $importOptionsExpanded)
                        }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                        Divider()

                        workflowSection(title: "Run", systemImage: "play.circle") {
                            transferPanel
                        }
                            .frame(width: runPanelWidth)
                    }
                }
            }
        }
        .frame(minWidth: 860, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(accentTint)
        .onAppear {
            _ = appState.validateDestination(allowCreatablePath: true)
            datePatternDraft = appState.settings.importDateFormat
        }
        .onChange(of: appState.settings.importDateFormat) { newValue in
            if datePatternDraft != newValue {
                datePatternDraft = newValue
            }
        }
        .sheet(item: $appState.importReport) { report in
            ImportReportView(report: report)
        }
        .sheet(isPresented: $managingDevices) {
            DeviceManagementView().environmentObject(appState)
        }
        .sheet(isPresented: $showingImportReport) {
            if let report = appState.lastImportReport {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Last import report").font(.title2.weight(.semibold))
                    ScrollView {
                        Text(report)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack {
                        Button("Copy report") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(report, forType: .string)
                        }
                        Spacer()
                        Button("Done") { showingImportReport = false }
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(24)
                .frame(width: 640, height: 440)
            }
        }
        .alert(
            item: Binding<AppAlert?>(
                get: { appState.alert?.buttons.isEmpty == true ? appState.alert : nil },
                set: { _ in appState.alert = nil }
            )
        ) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .sheet(item: Binding<AppAlert?>(
            get: { appState.alert?.buttons.isEmpty == false ? appState.alert : nil },
            set: { _ in appState.alert = nil }
        )) { alert in
            VStack(alignment: .leading, spacing: 16) {
                Text(alert.title).font(.title2.weight(.semibold))
                Text(alert.message)
                HStack {
                    Button("Cancel") {
                        appState.cancelImport()
                    }
                    Spacer()
                    ForEach(alert.buttons, id: \.title) { button in
                        Button(button.title) { alert.onSelect?(button.policy) }
                    }
                }
            }
            .padding(24)
            .frame(width: 420)
            .interactiveDismissDisabled()
        }
    }
}

private extension ContentView {
    var headerView: some View {
        HStack(spacing: 14) {
            Image(nsImage: Self.headerIcon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Camera Media Importer")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(red: 0.97, green: 0.95, blue: 0.91))
                    Text((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map { "v\($0)" } ?? "Development")
                        .font(.caption)
                        .foregroundStyle(Color(red: 0.70, green: 0.75, blue: 0.82))
                }
                Text(headerSubtitle)
                    .font(.caption)
                    .foregroundStyle(Color(red: 0.70, green: 0.75, blue: 0.82))
                    .lineLimit(1)
            }

            Spacer()

            if appState.lastImportReport != nil {
                Button("Last import report") { showingImportReport = true }
                    .disabled(appState.isImporting || appState.isScanning)
                    .help("View or copy the complete report from this app session")
            }

            importAction()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(headerFill)
    }

    func workflowSection<Content: View>(title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accentTint)
                    .frame(width: 18)
                Text(title)
                    .font(.headline)

                Spacer()

                if title == "Sources" {
                    statusDot
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(sectionHeaderFill)

            Divider()

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(sectionFill)
    }

    var statusDot: some View {
        Circle()
            .fill(statusTint)
            .frame(width: 8, height: 8)
            .help(statusHeadline)
    }

    var headerSubtitle: String {
        if appState.isImporting {
            return "Processing \(appState.processedCount) of \(appState.totalCount)"
        }
        let selected = appState.selectedCards.count
        let sourceText = selected == 1 ? "1 source selected" : "\(selected) sources selected"
        return "\(appState.settings.selectedDevice.name) • \(sourceText)"
    }

    var sectionFill: Color {
        Color(nsColor: .controlBackgroundColor).opacity(0.72)
    }

    var sectionHeaderFill: Color {
        surfaceTint.opacity(0.55)
    }
}
