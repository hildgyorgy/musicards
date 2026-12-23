import SwiftUI

struct LicenseSheet: View {
    struct Entry {
        let title: String
        let resource: String
        var fileExtension: String? = nil
        var isNotice = false
    }

    let entries: [Entry]
    let spacing: CGFloat
    var showsDividers = false
    let unavailableText: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) {
                    ForEach(entries.indices, id: \.self) { index in
                        if showsDividers, index > 0 {
                            Divider()
                        }
                        section(entries[index])
                    }
                }
                .padding(24)
            }
            .navigationTitle("Third-Party Licenses")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ entry: Entry) -> some View {
        if showsDividers {
            // Sync spaces titles and bodies like adjacent rows.
            heading(entry)
            resourceBody(entry)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                heading(entry)
                resourceBody(entry)
            }
        }
    }

    private func heading(_ entry: Entry) -> some View {
        Text(entry.title)
            .font(.headline)
    }

    @ViewBuilder
    private func resourceBody(_ entry: Entry) -> some View {
        let text = Text(resourceText(entry))
            .textSelection(.enabled)

        if entry.isNotice {
            text.font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            text.font(.system(.footnote, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func resourceText(_ entry: Entry) -> String {
        guard let url = Bundle.main.url(forResource: entry.resource, withExtension: entry.fileExtension),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return unavailableText
        }
        return text
    }
}
