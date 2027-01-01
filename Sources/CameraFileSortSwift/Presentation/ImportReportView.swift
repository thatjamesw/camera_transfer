import SwiftUI

struct ImportReportView: View {
    let report: ImportReport
    @Environment(\.dismiss) private var dismiss
    @State private var cannotOpen = false

    var body: some View {
        let result = report.result
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: result.cancelled ? "stop.circle.fill" : (report.hasIssues ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                    .font(.system(size: 34))
                    .foregroundStyle(result.cancelled || report.hasIssues ? Color.orange : .green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(report.title).font(.title2.weight(.semibold))
                    HStack(spacing: 6) {
                        Text(report.device).lineLimit(1)
                        Text("·")
                        Text(report.duration.formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2))) + " elapsed")
                            .fixedSize()
                    }
                    .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 0) {
                metric(report.verb, result.copied)
                Divider()
                metric("Skipped", result.skipped)
                Divider()
                metric("Duplicates", result.duplicates)
                    .help("Duplicates can be skipped, overwritten or kept alongside the original.")
                Divider()
                metric("Failed", result.failed, color: result.failed > 0 ? .red : .primary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 14)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            if result.cancelled {
                Text("Completed transfers were kept. Remaining files were left on the source.")
                    .foregroundStyle(.secondary)
            }
            Label(report.destination.path, systemImage: "folder")
                .lineLimit(1).truncationMode(.middle)
                .help(report.destination.path)
                .textSelection(.enabled)
            if report.hasIssues {
                if result.transferFailures.count + result.ejectFailures.count == 1 {
                    ViewThatFits(in: .vertical) {
                        issueList.fixedSize(horizontal: false, vertical: true)
                        ScrollView { issueList }
                    }
                    .frame(maxHeight: 120)
                } else {
                    ScrollView { issueList }.frame(height: 120)
                }
            }
            if cannotOpen {
                Text("The destination folder is unavailable. Check the drive connection.")
                    .foregroundStyle(.red)
            }
            HStack {
                Button("Open in Finder") {
                    cannotOpen = !NSWorkspace.shared.open(report.destination)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 504)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func metric(_ label: String, _ count: Int, color: Color = .primary) -> some View {
        VStack(spacing: 3) {
            Text(count.formatted()).font(.title2.weight(.semibold)).monospacedDigit()
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var issueList: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            issues("Transfer failures", report.result.transferFailures)
            issues("Eject issues", report.result.ejectFailures)
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func issues(_ title: String, _ messages: [String]) -> some View {
        if !messages.isEmpty {
            Text(title).font(.headline)
            ForEach(messages.indices, id: \.self) { index in
                Text(messages[index]).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
