import SwiftUI

struct SyncThirdPartyLicensesView: View {
    var body: some View {
        LicenseSheet(
            entries: [
                .init(title: "rsync 3.5.0", resource: "NOTICE.md", isNotice: true),
                .init(title: "GNU GPLv3 license", resource: "COPYING"),
                .init(title: "popt", resource: "popt-COPYING"),
                .init(title: "zlib", resource: "zlib-LICENSE")
            ],
            spacing: 24,
            showsDividers: true,
            unavailableText: "License text unavailable."
        )
        .frame(minWidth: 680, minHeight: 560)
    }
}
