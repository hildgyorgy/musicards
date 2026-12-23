import AppKit
import SwiftUI

struct SyncHeaderView: View {
    let onShowLicenses: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: AppDesign.contentGap) {
            Link(
                destination: URL(
                    string: "https://hildgyorgy.github.io/app-support/musicards-sync/#help"
                )!
            ) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(
                        width: AppDesign.headerAppIconSize,
                        height: AppDesign.headerAppIconSize
                    )
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: AppDesign.headerAppIconCornerRadius,
                            style: .continuous
                        )
                    )
                    .frame(
                        width: AppDesign.railWidth,
                        height: AppDesign.railControlHeight
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open MusiCards Sync Help, Support & Privacy")
            .accessibilityLabel("MusiCards Sync Help, Support & Privacy")

            Text("MusiCards Sync")
                .font(.largeTitle)
                .fontWeight(.semibold)

            Spacer()

            Button("Third-Party Licenses…") {
                onShowLicenses()
            }
            .buttonStyle(.link)
        }
        .padding(.bottom, 47)
    }
}

struct SyncRsyncStatusView: View {
    let status: RsyncStatusModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(status.localRsyncVersionText)
                .foregroundStyle(
                    status.localRsyncStatusIsError
                        ? Color.red
                        : Color.secondary
                )
                .help(
                    "\(status.localRsyncVersionText)\nMusiCards Sync uses this external local rsync executable."
                )

            if let remoteText = status.remoteRsyncVersionText {
                Text(remoteText)
                    .foregroundStyle(
                        status.remoteRsyncStatusIsError
                            ? Color.red
                            : Color.secondary
                    )
                    .help("\(remoteText)\n\(status.remoteRsyncHelpText)")
            }
        }
        .font(.system(.caption2, design: .monospaced))
        .lineLimit(1)
    }
}

struct WindowChromeConfigurator: NSViewRepresentable {
    let refreshToken: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()

        DispatchQueue.main.async {
            configure(view.window)
        }

        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(nsView.window)
        }
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }

        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
    }
}
