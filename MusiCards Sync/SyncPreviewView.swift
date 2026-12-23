import SwiftUI

struct SyncPreviewView: View {
    let model: SyncViewModel
    let onShowCheckLog: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: AppDesign.contentGap) {
            Button {
                model.checkSync()
            } label: {
                AppRailSymbol(
                    systemName: "magnifyingglass",
                    isEnabled: model.canCheck,
                    isActive: model.isChecking
                )
            }
            .buttonStyle(AppRailButtonStyle())
            .disabled(!model.canCheck)
            .help("Check Synchronization")
            .accessibilityLabel("Check Synchronization")

            VStack(alignment: .leading, spacing: 12) {
                AppSectionHeader("Sync Preview")

                previewContent
                if model.hasChecked, !model.preview.removalsAndReplacements.isEmpty {
                    DisclosureGroup("Destination items to remove or replace") {
                        let paths = model.preview.removalsAndReplacements
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(paths.indices, id: \.self) { index in
                                Text(verbatim: paths[index])
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.top, 6)
                    }
                }
                if !model.progress.checkLog.lines.isEmpty {
                    Button("Show Check Log") { onShowCheckLog() }
                        .disabled(model.isBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var previewContent: some View {
        if model.isChecking {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking for changes…")
                    .foregroundStyle(.secondary)
            }
        } else {
            if let errorMessage = model.errorMessage, model.syncPhase == .idle {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } else if !model.hasChecked {
                Text("Ready to check for changes")
                    .foregroundStyle(.secondary)
            }
            if model.hasChecked {
                if model.preview.hasChanges {
                    SyncSummaryView(
                        summary: SyncSummary(preview: model.preview),
                        usesPreviewLabels: true,
                        onlineOnlyModifiedFileCount: model.onlineOnlyModifiedFileCount
                    )
                } else {
                    Label(
                        "Music files are up to date",
                        systemImage: "checkmark.circle.fill"
                    )
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}
