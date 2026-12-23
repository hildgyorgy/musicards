import SwiftUI

struct ThirdPartyLicensesView: View {
    var body: some View {
        LicenseSheet(
            entries: [
                .init(title: "libFLAC", resource: "libFLAC-LICENSE", fileExtension: "txt"),
                .init(title: "libogg", resource: "libogg-LICENSE", fileExtension: "txt")
            ],
            spacing: 28,
            unavailableText: "Licence text unavailable."
        )
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }
}
