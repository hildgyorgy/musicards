import SwiftUI

struct NavidromeProfileList: View {
    @ObservedObject var navidromeConnection: NavidromeConnectionStore
    let profileControlHeight: CGFloat
    let onSelect: (UUID) -> Void
    let onDelete: (UUID) -> Void
    let onCreate: () -> Void

    @State private var profileToDelete: NavidromeConnectionProfile?

    var body: some View {
        Group {
            #if os(iOS)
            List { connectionProfileRows }
                .listStyle(.plain)
                .listRowSpacing(0)
                .contentMargins(.vertical, 0, for: .scrollContent)
            #else
            ScrollView {
                LazyVStack(spacing: 0) { connectionProfileRows }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
            }
            #endif
        }
        .frame(width: 320, height: min(440, CGFloat(navidromeConnection.connectionProfiles.count + 1) * profileControlHeight + 8))
        .alert(
            "Delete saved profile?",
            isPresented: Binding(
                get: { profileToDelete != nil },
                set: { if !$0 { profileToDelete = nil } }
            ),
            presenting: profileToDelete
        ) { profile in
            Button("Delete", role: .destructive) { onDelete(profile.id) }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            Text("Delete “\(profile.name)” and its saved sign-in details?")
        }
    }

    @ViewBuilder
    private var connectionProfileRows: some View {
        ForEach(navidromeConnection.connectionProfiles) { profile in
            HStack(spacing: 8) {
                Button {
                    onSelect(profile.id)
                } label: {
                    HStack {
                        Text(profile.name)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        if navidromeConnection.selectedConnectionProfileID == profile.id {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: profileControlHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(role: .destructive) {
                    profileToDelete = profile
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.red)
                        .frame(width: profileControlHeight, height: profileControlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete profile \(profile.name)")
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 12))
        }
        Button {
            onCreate()
        } label: {
            Label("New profile", systemImage: "plus")
                .frame(maxWidth: .infinity, minHeight: profileControlHeight, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 12))
    }
}
