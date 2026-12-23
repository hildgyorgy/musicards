import SwiftUI

struct SyncDestinationView: View {
    let model: SyncViewModel
    let onAddRemoteLocation: () -> Void
    let onChooseFolder: () -> Void
    let onRemoveRemoteLocation: () -> Void

    @State private var showDestinationPicker = false

    var body: some View {
        HStack(alignment: .center, spacing: AppDesign.contentGap) {
            Button {
                showDestinationPicker = true
            } label: {
                AppRailSymbol(
                    systemName: "arrow.right",
                    isEnabled: !model.isBusy
                )
            }
            .buttonStyle(AppRailButtonStyle())
            .disabled(model.isBusy)
            .help("Choose Destination")
            .accessibilityLabel("Choose Destination")
            .popover(
                isPresented: $showDestinationPicker,
                arrowEdge: .trailing
            ) {
                destinationPicker
            }

            VStack(alignment: .leading, spacing: AppDesign.detailSpacing) {
                AppSectionHeader("Destination")

                Text(destinationDisplayName(model.configuration.destination))
                    .font(.title3)
                    .fontWeight(.semibold)

                Text(model.configuration.destination.remoteDestination)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(model.configuration.destination.remoteDestination)

                if let error = model.destinationSelectionError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var destinationPicker: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !model.destinationOptions.isEmpty {
                ForEach(model.destinationOptions) { profile in
                    Button {
                        showDestinationPicker = false
                        model.selectDestination(profile)
                    } label: {
                        HStack(spacing: 12) {
                            Text(destinationDisplayName(profile))
                            Spacer(minLength: 24)
                            if model.configuration.destination == profile {
                                Image(systemName: "checkmark")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Divider()
                    .padding(.vertical, 3)
            }

            destinationPickerButton("Add Remote Location…") {
                showDestinationPicker = false
                DispatchQueue.main.async {
                    onAddRemoteLocation()
                }
            }

            destinationPickerButton("External Drive…") {
                showDestinationPicker = false
                DispatchQueue.main.async {
                    onChooseFolder()
                }
            }

            if model.configuration.destination.kind == .remote {
                Divider()
                    .padding(.vertical, 3)
                destinationPickerButton(
                    "Remove Current Remote Location…",
                    foregroundStyle: .red
                ) {
                    showDestinationPicker = false
                    DispatchQueue.main.async {
                        onRemoveRemoteLocation()
                    }
                }
            }
        }
        .padding(8)
        .frame(minWidth: 270)
    }

    private func destinationPickerButton(
        _ title: String,
        foregroundStyle: Color = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(foregroundStyle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func destinationDisplayName(
        _ profile: DestinationProfile
    ) -> String {

        if profile == .unconfigured {
            return "Choose Destination"
        }

        guard profile.kind == .local else {
            return profile.name
        }

        let components = URL(
            fileURLWithPath: profile.path
        ).pathComponents

        if let volumesIndex = components.firstIndex(of: "Volumes"),
           components.indices.contains(volumesIndex + 1) {

            let volumeName = components[volumesIndex + 1]
            return "\(volumeName)"
        }

        return "Local Folder"
    }
}
