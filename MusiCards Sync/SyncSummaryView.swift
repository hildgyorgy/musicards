import SwiftUI

struct SyncSummaryView: View {
    let summary: SyncSummary
    var indexSummary: LibraryIndexSyncSummary? = nil
    var usesPreviewLabels = false
    var onlineOnlyModifiedFileCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let indexSummary {
                summaryStatusRow(
                    "Library index generated",
                    isCompleted: indexSummary.indexGenerated
                )
                if let readyAlbumCount =
                        indexSummary.musicBrainzReadyAlbumCount,
                   let totalAlbumCount = indexSummary.totalAlbumCount {
                    summaryRatioRow(
                        "MusicBrainz-ready albums",
                        numerator: readyAlbumCount,
                        denominator: totalAlbumCount
                    )
                }
                summaryStatusRow(
                    "Previous index removed",
                    isCompleted: indexSummary.previousIndexRemoved
                )
            }

            summaryRow("New files", summary.newFiles)
            summaryRow("Modified files", summary.modifiedFiles)
            summaryRow("New folders", summary.newFolders)
            summaryRow("New symbolic links", summary.newLinks)
            summaryRow("Modified symbolic links", summary.modifiedLinks)
            summaryRow("File type changes", summary.typeChanges)
            summaryRow(
                usesPreviewLabels ? "Files to delete" : "Deleted files",
                summary.deletedFiles
            )
            summaryRow(
                usesPreviewLabels ? "Folders to delete" : "Deleted folders",
                summary.deletedFolders
            )
            summaryRow("System cleanup", summary.systemCleanup)

            if usesPreviewLabels,
               onlineOnlyModifiedFileCount > 0 {
                onlineOnlyWarning(onlineOnlyModifiedFileCount)
            }

            if let indexSummary {
                summaryStatusRow(
                    "New index published",
                    isCompleted: indexSummary.newIndexPublished
                )
            }
        }
    }

    private func onlineOnlyWarning(_ count: Int) -> some View {
        Label {
            Text(
                count == 1
                    ? "1 modified file is online-only. Dropbox may report a different modification date, so it may be downloaded and transferred again even if its contents have not changed."
                    : "\(count) modified files are online-only. Dropbox may report different modification dates, so these files may be downloaded and transferred again even if their contents have not changed."
            )
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
    }

    private func summaryStatusRow(
        _ title: String,
        isCompleted: Bool
    ) -> some View {
        HStack(spacing: 18) {
            Text(title)
                .frame(width: 190, alignment: .leading)

            Text(isCompleted ? "Done" : "Not completed")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)

            Spacer()
        }
    }

    private func summaryRatioRow(
        _ title: String,
        numerator: Int,
        denominator: Int
    ) -> some View {
        HStack(spacing: 18) {
            Text(title)
                .frame(width: 190, alignment: .leading)

            Text("\(numerator.formatted()) / \(denominator.formatted())")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer()
        }
    }

    private func summaryRow(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 18) {
            Text(title)
                .frame(width: 190, alignment: .leading)

            Text(count.formatted())
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer()
        }
    }
}
