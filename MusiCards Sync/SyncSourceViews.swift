import SwiftUI

struct SyncSourceView: View {
    let path: String
    let isBusy: Bool
    let onChooseFolder: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: AppDesign.contentGap) {
            Button {
                onChooseFolder()
            } label: {
                AppRailSymbol(
                    systemName: "arrow.left",
                    isEnabled: !isBusy
                )
            }
            .buttonStyle(AppRailButtonStyle())
            .disabled(isBusy)
            .help("Choose Source")
            .accessibilityLabel("Choose Source")

            VStack(alignment: .leading, spacing: AppDesign.detailSpacing) {
                AppSectionHeader("Source")

                Text("Music Library")
                    .font(.title3)
                    .fontWeight(.semibold)

                Text(path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(path)
            }
        }
    }
}

struct SyncSourceIndexView: View {
    let canCreateIndex: Bool
    let isIndexing: Bool
    let statusText: String
    let onCreate: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: AppDesign.contentGap) {
            Button {
                onCreate()
            } label: {
                AppRailSymbol(
                    systemName: "doc.text.magnifyingglass",
                    isEnabled: canCreateIndex,
                    isActive: isIndexing
                )
            }
            .buttonStyle(AppRailButtonStyle())
            .disabled(!canCreateIndex)
            .help("Create Index in Source Library")
            .accessibilityLabel("Create Index in Source Library")

            VStack(alignment: .leading, spacing: AppDesign.detailSpacing) {
                AppSectionHeader("Library Index")

                Text("Create index in source library")
                    .font(.title3)
                    .fontWeight(.semibold)

                Text(statusText)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(statusText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
