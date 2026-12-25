//
//  LibraryConnectionView.swift
//  MusiCards
//

import SwiftUI

struct LibraryConnectionView: View {
    @ObservedObject var localLibrary: LocalLibraryStore
    @ObservedObject var navidromeConnection: NavidromeConnectionStore
    @Binding var activeLibrarySource: LibrarySource?
    let onConnectExisting: () -> Void
    let onDisconnect: () -> Void
    @Environment(\.dismiss) private var dismiss

    private enum NavidromeField: Hashable {
        case localAddress
        case remoteAddress
        case username
        case password
        case profileName
    }

    @FocusState private var focusedNavidromeField: NavidromeField?
    @State private var selectedSource: LibrarySource = .local
    @State private var isEditingSavedPassword = false
    @State private var showsConnectionProfiles = false

    private var localIsConnected: Bool {
        localLibrary.summary.folderCount > 0
    }

    private var navidromeIsConnected: Bool {
        navidromeConnection.savedProfile != nil
            && navidromeConnection.identity != nil
    }

    var body: some View {
        Group {
            #if os(iOS)
            NavigationStack {
                sourceForm
                    .navigationTitle("Music source")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            #else
            VStack(spacing: 0) {
                MusiCardsSettingsSheetHeader(title: "Music source") {
                    dismiss()
                }
                sourcePicker
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                    .padding(.bottom, 8)
                sourceForm
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
            }
            .frame(
                width: MacWindowMetrics.contentSize.width - 4,
                height: MacWindowMetrics.contentSize.height * 0.78
            )
            #endif
        }
        .onAppear {
            syncSelectedSource()
            if activeLibrarySource == nil {
                activeLibrarySource = selectedSource
            }
        }
        .task {
            if navidromeIsConnected {
                await navidromeConnection.refreshReachableEndpoint()
            }
        }
        .onChange(of: navidromeIsConnected) { oldValue, newValue in
            guard oldValue && !newValue else { return }
            activeLibrarySource = LibrarySourceSelectionPolicy
                .sourceAfterDisconnect(
                    .navidrome,
                    activeSource: activeLibrarySource,
                    localIsConnected: localIsConnected,
                    navidromeIsConnected: false
                ) ?? .local
            syncSelectedSource()
        }
        .onChange(of: localIsConnected) { oldValue, newValue in
            guard oldValue && !newValue else { return }
            activeLibrarySource = LibrarySourceSelectionPolicy
                .sourceAfterDisconnect(
                    .local,
                    activeSource: activeLibrarySource,
                    localIsConnected: false,
                    navidromeIsConnected: navidromeIsConnected
                ) ?? .local
            syncSelectedSource()
        }
        .onChange(of: navidromeConnection.isConnecting) { wasConnecting, isConnecting in
            if wasConnecting && !isConnecting && isSavedNavidromeConnectionCurrent {
                isEditingSavedPassword = false
            }
        }
    }

    private var sourceForm: some View {
        Form {
            #if os(iOS)
            Section {
                sourcePicker
                    .listRowBackground(Color.clear)
            }
            #endif

            if selectedSource == .navidrome {
                navidromeContent
            } else {
                localContent
            }
        }
        #if os(iOS)
        .listSectionSpacing(selectedSource == .navidrome ? .custom(12) : .default)
        #endif
    }

    private var sourcePicker: some View {
        #if os(iOS)
        IOSGlassPicker(
            first: ("This device", .local),
            second: ("Navidrome", .navidrome),
            selection: Binding(get: { selectedSource }, set: selectSource)
        )
        #else
        MacGlassPicker(
            title: "Music source",
            first: ("This device", .local),
            second: ("Navidrome", .navidrome),
            selection: Binding(get: { selectedSource }, set: selectSource)
        )
        #endif
    }

    private func selectSource(_ source: LibrarySource) {
        guard selectedSource != source else { return }
        switch selectedSource {
        case .local:
            localLibrary.cancelPendingFolderConnection()
        case .navidrome:
            navidromeConnection.cancelPendingVerification()
        }
        focusedNavidromeField = nil
        selectedSource = source
        activeLibrarySource = source
    }

    private func syncSelectedSource() {
        if let activeLibrarySource {
            selectedSource = activeLibrarySource
        } else if navidromeIsConnected && !localIsConnected {
            selectedSource = .navidrome
        } else {
            selectedSource = .local
        }
    }

    @ViewBuilder
    private var localContent: some View {
        Section {
            Button(action: onConnectExisting) {
                HStack {
                    Text("Select music folder")
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(localLibrary.isScanning)

            if let selectedFolderDisplayPath = localLibrary.selectedFolderDisplayPath {
                Text(selectedFolderDisplayPath)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } else {
                Text("No folder selected")
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            if localLibrary.isScanning {
                Text("Connecting…")
                    .foregroundStyle(.blue)
                    .frame(maxWidth: .infinity)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            } else if localIsConnected {
                Text("Connected")
                    .foregroundStyle(.blue)
                    .frame(maxWidth: .infinity)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            } else {
                Text("Not connected")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            }

            if localIsConnected {
                Button(role: .destructive, action: onDisconnect) {
                    Text("Disconnect library")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                }
                #if os(macOS)
                .buttonStyle(.plain)
                #endif
            }
        } footer: {
            VStack(alignment: .leading, spacing: 12) {
                if let errorMessage = localLibrary.connectionErrorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
                Text("To play music from this device, first prepare your music folder with MusiCards for Mac, then select it here. MusiCards creates the index (\(Text("library.json").bold())) needed to match your files with MusicBrainz; you don’t need to edit it yourself.")
                #if os(macOS)
                Text("Tag your files with MusicBrainz Picard first. Use Create / update library index on the home screen whenever you add or change music.")
                #else
                Text("Tag your files with MusicBrainz Picard first. Use MusiCards for Mac to update the index whenever you add or change music.")
                #endif
            }
            .font(.subheadline)
        }
    }

    @ViewBuilder
    private var navidromeContent: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                navidromeAddressHeading(
                    "Local network address",
                    isActive: navidromeConnection.isDraftConnectionCurrent
                        && navidromeConnection.endpointState == .local
                        && navidromeConnection.homeServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            == navidromeConnection.homeBaseURL?.absoluteString
                )
                TextField(
                    "",
                    text: $navidromeConnection.homeServerURL,
                    prompt: addressPrompt("http://server.local:4533")
                )
                .font(.system(.body, design: .monospaced))
                .accessibilityLabel("Local network address")
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textContentType(.URL)
                #else
                .labelsHidden()
                #endif
                .focused($focusedNavidromeField, equals: .localAddress)
            }

            VStack(alignment: .leading, spacing: 6) {
                navidromeAddressHeading(
                    "Remote address",
                    isActive: navidromeConnection.isDraftConnectionCurrent
                        && navidromeConnection.endpointState == .remote
                        && navidromeConnection.remoteServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            == navidromeConnection.remoteBaseURL?.absoluteString
                )
                TextField(
                    "",
                    text: $navidromeConnection.remoteServerURL,
                    prompt: addressPrompt("https://")
                )
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel("Remote address")
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    #else
                    .labelsHidden()
                    #endif
                    .focused($focusedNavidromeField, equals: .remoteAddress)
            }
            LabeledContent("Username") {
                TextField(
                    "",
                    text: $navidromeConnection.username,
                    prompt: Text("Username")
                )
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("Username")
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    #else
                    .labelsHidden()
                    #endif
                    .focused($focusedNavidromeField, equals: .username)
            }

            LabeledContent("Password") {
                passwordControl
            }
        } header: {
            Text("Navidrome server")
        }
        .disabled(navidromeConnection.isConnecting)
        .headerProminence(.increased)

        Section {
            HStack(spacing: 12) {
                Button {
                    focusedNavidromeField = nil
                    if isSavedNavidromeConnectionCurrent {
                        Task { await navidromeConnection.refreshReachableEndpoint(inParallel: true) }
                    } else {
                        navidromeConnection.beginVerification()
                    }
                } label: {
                    Text(connectButtonTitle)
                        .foregroundStyle(.blue)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .glassEffect(.regular.tint(.blue.opacity(0.18)), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(navidromeConnection.isConnecting
                    || (isSavedNavidromeConnectionCurrent && navidromeConnection.endpointState.failure == nil))

                Button(role: .destructive) {
                    focusedNavidromeField = nil
                    isEditingSavedPassword = false
                    navidromeConnection.removeServer()
                } label: {
                    Text("Disconnect")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .glassEffect(.regular.tint(.red.opacity(0.18)), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!navidromeIsConnected && !navidromeConnection.isConnecting)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(sourceControlInsets)
        } footer: {
            if let message = navidromeConnection.endpointState.failure?.errorDescription {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
        }

        Section {
            HStack {
                Text("Connection profile")
                Spacer(minLength: 8)
                TextField("New profile", text: $navidromeConnection.serverName)
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("Connection profile name")
                    .focused($focusedNavidromeField, equals: .profileName)
                    #if os(iOS)
                    .autocorrectionDisabled()
                    #else
                    .labelsHidden()
                    #endif
                Button {
                    focusedNavidromeField = nil
                    showsConnectionProfiles = true
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 28, minHeight: profileControlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose connection profile")
                .popover(isPresented: $showsConnectionProfiles) {
                    connectionProfilesList
                        #if os(iOS)
                        .presentationCompactAdaptation(.popover)
                        #endif
                }
            }
            .disabled(navidromeConnection.isConnecting)
            .frame(minHeight: profileControlHeight)
            .listRowInsets(sourceControlInsets)

            Button {
                focusedNavidromeField = nil
                navidromeConnection.saveConnectionProfile()
                if navidromeConnection.errorMessage == nil { isEditingSavedPassword = false }
            } label: {
                Text(navidromeConnection.selectedConnectionProfileID == nil
                    ? "Save profile" : "Save changes")
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: profileControlHeight)
            }
            .buttonStyle(.plain)
            .foregroundStyle(navidromeConnection.canSaveConnectionProfile ? Color.blue : Color.secondary)
            .disabled(!navidromeConnection.canSaveConnectionProfile)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .listRowInsets(sourceControlInsets)
        } footer: {
            VStack(alignment: .leading, spacing: 12) {
                if navidromeConnection.activeEndpointURL != nil && navidromeConnection.selectedConnectionProfileID == nil {
                    Text("Connected. Name this connection and tap Save profile to keep it in your list.")
                }
                if let errorMessage = navidromeConnection.errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                } else if navidromeConnection.activeEndpointURL != nil,
                          navidromeConnection.connectionStatus == .partiallyVerified {
                    Text(NavidromeConnectionStatus.partiallyVerified.rawValue)
                }
                Text("Navidrome provides the music catalog and MusicBrainz IDs, so this source does not need \(Text("library.json").bold()). Tag your files with MusicBrainz Picard and let Navidrome scan them.")
                Text("For playback on \(Text("THIS DEVICE").bold()), enter at least one address.")
                Text("For playback on a \(Text("UPNP RENDERER").bold()), an active \(Text("LOCAL").bold()) Navidrome connection is required. With a remote connection, choose System audio.")
            }
            .font(.subheadline)
        }
    }

    private func navidromeAddressHeading(_ title: String, isActive: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 8)
            if isActive {
                Text("ACTIVE")
                    .font(.subheadline)
                    .foregroundStyle(.blue)
                    .accessibilityLabel("Active connection")
            }
        }
    }

    private func addressPrompt(_ value: String) -> Text {
        Text(verbatim: value)
            .foregroundColor(.secondary)
    }

    @ViewBuilder
    private var passwordControl: some View {
        if navidromeConnection.hasStoredPassword
            && navidromeConnection.password.isEmpty
            && !isEditingSavedPassword {
            Button {
                isEditingSavedPassword = true
                Task { @MainActor in
                    await Task.yield()
                    focusedNavidromeField = .password
                }
            } label: {
                Text("••••••••••••")
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Change saved password")
        } else {
            SecureField("Password", text: $navidromeConnection.password)
                .multilineTextAlignment(.trailing)
                #if os(iOS)
                .textContentType(.password)
                #else
                .labelsHidden()
                #endif
                .focused($focusedNavidromeField, equals: .password)
        }
    }

    private var connectButtonTitle: String {
        if navidromeConnection.isConnecting { return "Connecting…" }
        guard isSavedNavidromeConnectionCurrent else { return "Connect" }
        switch navidromeConnection.endpointState {
        case .unavailable: return "Reconnect"
        case .checking: return "Checking…"
        default: return "Connected"
        }
    }

    private var isSavedNavidromeConnectionCurrent: Bool {
        navidromeConnection.isDraftConnectionCurrent
    }

    private var profileControlHeight: CGFloat {
        #if os(iOS)
        44
        #else
        28
        #endif
    }

    private var sourceControlInsets: EdgeInsets {
        #if os(iOS)
        EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)
        #else
        EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        #endif
    }

    private var connectionProfilesList: some View {
        NavidromeProfileList(
            navidromeConnection: navidromeConnection,
            profileControlHeight: profileControlHeight,
            onSelect: { id in
                navidromeConnection.selectConnectionProfile(id)
                isEditingSavedPassword = false
                showsConnectionProfiles = false
            },
            onDelete: { id in
                navidromeConnection.deleteConnectionProfile(id)
                isEditingSavedPassword = false
            },
            onCreate: {
                navidromeConnection.newConnectionProfile()
                isEditingSavedPassword = false
                showsConnectionProfiles = false
            }
        )
    }
}
