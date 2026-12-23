import SwiftUI

struct SyncProgressView: View {
    let title: String
    let log: SyncLog
    let isRunning: Bool
    let progress: Double?
    let progressLabel: String?
    let onStop: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if isRunning && progress == nil {
                    ProgressView()
                        .controlSize(.small)
                }

                Text(title)
                    .font(.headline)
                    .help(title)

                Spacer()

                if isRunning {
                    Button("Stop", role: .destructive) {
                        onStop()
                    }
                } else {
                    Button("Close") {
                        onClose()
                    }
                }
            }

            if isRunning, let progress {
                VStack(spacing: 6) {
                    HStack {
                        Spacer()
                        Text(
                            progressLabel ??
                                "\(Int((progress * 100).rounded()))%"
                        )
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                        .controlSize(.small)
                }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if log.omittedCount > 0 {
                            Text("\(log.omittedCount.formatted()) earlier log lines omitted")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(log.omittedCount..<log.totalCount, id: \.self) { index in
                            Text(log.lines[index - log.omittedCount])
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(12)
                }
                .background(.quaternary.opacity(0.3))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .onChange(of: log.totalCount) { _, _ in
                    guard !log.lines.isEmpty else { return }

                    proxy.scrollTo(
                        log.totalCount - 1,
                        anchor: .bottom
                    )
                }
            }
        }
        .padding(20)
        .frame(
            minWidth: 700,
            idealWidth: 800,
            minHeight: 420,
            idealHeight: 520
        )
    }
}
