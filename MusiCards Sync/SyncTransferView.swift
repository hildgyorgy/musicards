import SwiftUI

struct SyncTransferView: View {
    let model: SyncViewModel

    var body: some View {
        HStack(alignment: .top, spacing: AppDesign.contentGap) {
            Button {
                model.showSyncConfirmation = true
            } label: {
                AppRailSymbol(
                    systemName: "arrow.triangle.2.circlepath",
                    isEnabled: model.canSync,
                    isActive: model.isSyncing
                )
            }
            .buttonStyle(AppRailButtonStyle())
            .disabled(!model.canSync)
            .help("Start Synchronization")
            .accessibilityLabel("Start Synchronization")

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    AppSectionHeader("Sync")

                    Spacer()

                    if let progressText = model.progress.fileProgressText(for: model.syncPhase) {
                        Text(progressText)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text("—")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                AppThinProgressBar(value: model.progress.fraction ?? 0)

                if let syncStatusText = model.syncStatusText {
                    Text(syncStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(syncStatusText)
                }

                if let syncSummary = model.displayedSyncSummary {
                    SyncSummaryView(
                        summary: syncSummary,
                        indexSummary: model.displayedLibraryIndexSyncSummary
                    )
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
