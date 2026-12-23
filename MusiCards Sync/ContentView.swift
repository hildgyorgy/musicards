import SwiftUI
import AppKit

struct ContentView: View {

    let model: SyncViewModel
    @State private var showRemoteLocationSetup = false
    @State private var showRemoveRemoteConfirmation = false
    @State private var showThirdPartyLicenses = false
    @State private var showCheckLog = false

    var body: some View {
        @Bindable var model = model
        @Bindable var progress = model.progress

        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                SyncHeaderView { showThirdPartyLicenses = true }

                VStack(alignment: .leading, spacing: AppDesign.sectionGap) {
                    SyncSourceView(path: model.configuration.sourcePath, isBusy: model.isBusy) {
                        chooseSourceFolder()
                    }
                    SyncSourceIndexView(
                        canCreateIndex: model.canCreateSourceIndex,
                        isIndexing: model.isIndexingSource,
                        statusText: model.sourceIndexStatusText,
                        onCreate: { model.createSourceLibraryIndex() }
                    )
                    SyncDestinationView(
                        model: model,
                        onAddRemoteLocation: { showRemoteLocationSetup = true },
                        onChooseFolder: { chooseDestinationFolder() },
                        onRemoveRemoteLocation: { showRemoveRemoteConfirmation = true }
                    )
                    SyncPreviewView(model: model) { showCheckLog = true }
                    SyncTransferView(model: model)
                }

                Spacer(minLength: 24)

                SyncRsyncStatusView(status: model.rsyncStatus)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppDesign.contentPadding)
            .padding(.bottom, 12)
        }
        .frame(minWidth: 760, minHeight: 320)
        .confirmationDialog(
            "Start synchronization?",
            isPresented: $model.showSyncConfirmation
        ) {
            if model.preview.removalsAndReplacements.isEmpty {
                Button("Sync") { model.performSync() }
                    .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } else {
                Button("Sync", role: .destructive) { model.performSync() }
                Button("Cancel", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
            }
        } message: {
            Text(model.syncConfirmationMessage)
        }
        .alert("Delete \(model.largeDeletionFileCount) files?", isPresented: $model.showLargeDeletionConfirmation) {
            Button("Delete files and sync", role: .destructive) { model.confirmLargeDeletion() }
            Button("Cancel", role: .cancel) { model.cancelLargeDeletion() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Synchronization will remove these files from the destination.")
        }
        .sheet(isPresented: $progress.isPresented) {
            SyncProgressView(
                title: model.progress.title,
                log: model.progress.log,
                isRunning: model.isBusy,
                progress: model.isSyncing ? model.progress.fraction : nil,
                progressLabel: model.progress.fileProgressText(for: model.syncPhase),
                onStop: { model.stopCurrentOperation() },
                onClose: {
                    model.progress.isPresented = false
                }
            )
        }
        .sheet(isPresented: $showCheckLog) {
            SyncProgressView(
                title: "Check Log",
                log: model.progress.checkLog,
                isRunning: false,
                progress: nil,
                progressLabel: nil,
                onStop: {},
                onClose: { showCheckLog = false }
            )
        }
        .sheet(isPresented: $showRemoteLocationSetup) {
            RemoteLocationSetupView { profile, password, approvedHostFingerprint in
                try await model.pairAndAddRemoteDestination(
                    profile,
                    password: password,
                    approvedHostFingerprint: approvedHostFingerprint
                )
            }
        }
        .sheet(isPresented: $showThirdPartyLicenses) {
            SyncThirdPartyLicensesView()
        }
        .confirmationDialog(
            "Remove remote location?",
            isPresented: $showRemoveRemoteConfirmation
        ) {
            Button("Remove", role: .destructive) {
                model.removeCurrentRemoteDestination()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the saved location from MusiCards Sync. It does not delete music or SSH keys from the server.")
        }
        .background(
            WindowChromeConfigurator(refreshToken: model.hasChecked)
        )
        .task {
            await model.loadRsyncVersion()
        }
        .task(id: model.configuration.destination.id) {
            await model.loadRemoteRsyncVersion()
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.didMountNotification
            )
        ) { _ in
            model.localVolumesDidChange()
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.didUnmountNotification
            )
        ) { _ in
            model.localVolumesDidChange()
        }
    }

    private func chooseSourceFolder() {
        let panel = NSOpenPanel()

        panel.title = "Choose Music Source Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        if panel.runModal() == .OK,
           let url = panel.url {
            model.selectSource(path: url.path)
        }
    }

    private func chooseDestinationFolder() {
        let panel = NSOpenPanel()

        panel.title = "Choose Destination Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        if panel.runModal() == .OK,
           let url = panel.url {
            model.selectLocalDestination(path: url.path)
        }
    }
}

#Preview {
    ContentView(model: SyncViewModel())
}
