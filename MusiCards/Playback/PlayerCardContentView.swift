//
//  PlayerCardContentView.swift
//  MusiCards
//

import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct PlayerArtworkCache {
    private var data: Data?
    private var image: CGImage?

    func image(for data: Data?) -> CGImage? {
        self.data == data ? image : nil
    }

    mutating func update(with data: Data?) {
        guard self.data != data else { return }
        self.data = data
        image = data.flatMap { Self.decode($0) }
    }

    @concurrent nonisolated static func watchThumbnail(from data: Data) async -> Data? {
        guard !Task.isCancelled, let image = decode(data, maxPixelSize: 160) else { return nil }
        for quality in [0.74, 0.5] {
            let result = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                result, UTType.jpeg.identifier as CFString, 1, nil
            ) else { return nil }
            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: quality
            ] as CFDictionary)
            if CGImageDestinationFinalize(destination), result.length <= 16_000 {
                return result as Data
            }
        }
        return nil
    }

    nonisolated private static func decode(_ data: Data, maxPixelSize: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var options: [String: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways as String: true,
            kCGImageSourceCreateThumbnailWithTransform as String: true,
            kCGImageSourceShouldCacheImmediately as String: true
        ]
        if let maxPixelSize {
            options[kCGImageSourceThumbnailMaxPixelSize as String] = maxPixelSize
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

struct PlayerCardContentView: View {
    @ObservedObject var controller: PlaybackController
    @ObservedObject var detailStore: TrackDetailStore
    let onSelectArtist: (String) -> Void

    @State private var selectedDetailPage = 1
    @State private var signalMeterObserverID = UUID()
    @State private var artworkCache = PlayerArtworkCache()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if let item = controller.currentItem {
                expandedPlayer(item)
            } else {
                idlePlayer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { updateSignalMetering() }
        .onDisappear {
            controller.setSignalMeteringActive(false, observerID: signalMeterObserverID)
        }
        .onChange(of: scenePhase) { _, _ in updateSignalMetering() }
        .onChange(of: reduceMotion) { _, _ in updateSignalMetering() }
        .onChange(of: controller.currentItem?.track.artworkData, initial: true) { _, data in
            artworkCache.update(with: data)
        }
        .task(id: controller.currentItem?.track.recordingID) {
            selectedDetailPage = 1
            if let recordingID = controller.currentItem?.track.recordingID {
                detailStore.fetchIfNeeded(recordingID: recordingID)
            }
        }
    }

    private func updateSignalMetering() {
        controller.setSignalMeteringActive(
            scenePhase == .active && !reduceMotion,
            observerID: signalMeterObserverID
        )
    }

    private var idlePlayer: some View {
        VStack(spacing: 0) {
            Spacer()

            Text("SELECT PLAYABLE TRACKS")
                .font(.footnote)
                .tracking(AppStyle.cardLabelTracking)
                .foregroundStyle(.secondary)

            Spacer()

            CollapsedPlayerBar(
                controller: controller,
                contentInset: 0,
                isPlaceholder: true
            )
            .frame(height: expandedTransportHeight)
            #if os(macOS)
            .offset(y: DeckStyle.contentTopSpacing)
            #endif
        }
    }

    @ViewBuilder
    private func expandedPlayer(_ item: PlaybackQueueItem) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView {
                VStack(spacing: 0) {
                    releaseIdentity(item.track)
                    playerTrackDetails(item)
                    playerFooter(item)
                }
            }
        } else {
            playerWithPinnedTransport(item)
        }
    }

    private func playerWithPinnedTransport(_ item: PlaybackQueueItem) -> some View {
        VStack(spacing: 0) {
            releaseIdentity(item.track)
                .padding(.top, releaseIdentityTopInset)

            ScrollView {
                playerTrackDetails(item)
            }
            .scrollIndicators(.hidden)

            playerFooter(item)
            #if os(macOS)
            // Pull the footer into the space reserved below the Mac card header.
                .offset(y: DeckStyle.contentTopSpacing)
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func playerTrackDetails(_ item: PlaybackQueueItem) -> some View {
        LazyVStack(
            alignment: .leading,
            spacing: 0,
            pinnedViews: dynamicTypeSize.isAccessibilitySize ? [] : [.sectionHeaders]
        ) {
            playerMetadataLabel(mediumTrackTitle(item.track))
                .padding(.top, 14)

            Section {
                TrackDetailPagerView(
                    selectedPage: $selectedDetailPage,
                    recordingID: item.track.recordingID,
                    detailStore: detailStore,
                    onSelectArtist: onSelectArtist
                )
                .padding(.top, 8)
                .padding(.bottom, 10)
            } header: {
                trackTitleRow(item.track)
            }
        }
    }

    private func playerFooter(_ item: PlaybackQueueItem) -> some View {
        VStack(spacing: 0) {
            // One text block gives both explicit lines the same fitted font.
            playerMetadataLabel("\(sourceTitle(item))\n\(outputTitle)", compact: true)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.75)
                .padding(.top, 6)
                .padding(.bottom, 12 + playerFooterInfoSpacing)

            if controller.canControlOutputVolume {
                RendererVolumeControl(controller: controller)
                    .padding(.bottom, 6)
            }

            if let notice = controller.rendererPlaybackNotice {
                Text(notice)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 6)
            }

            if controller.isRendererReconnecting {
                Text("Reconnecting to renderer… Music may still be playing.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 6)
            }

            if case .failed(let failure) = controller.status {
                Text(failure.message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 6)
            }

            CollapsedPlayerBar(
                controller: controller,
                contentInset: 0,
                showsOutputStatus: false
            )
            .frame(height: expandedTransportHeight)
        }
    }

    private func releaseIdentity(_ track: PlaybackTrack) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        return layout {
            artwork(track.artworkData)
                .frame(width: artworkSize, height: artworkSize)

            VStack(alignment: .leading, spacing: 6) {
                Text(track.albumTitle.isEmpty ? track.title : track.albumTitle)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)

                Text(track.artist)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func playerMetadataLabel(_ title: String, compact: Bool = false) -> some View {
        Text(title)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, compact ? 0 : 6)
            .padding(.bottom, compact ? 0 : 6)
    }

    @ViewBuilder
    private func artwork(_ data: Data?) -> some View {
        if let image = artworkCache.image(for: data) {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
                .overlay {
                    Image(systemName: "music.note")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
        }
    }

    private func trackTitleRow(_ track: PlaybackTrack) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Text(track.title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }

            Text(MBTextFormatter.playbackTime(controller.preparedDuration ?? track.duration ?? 0))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func mediumTrackTitle(_ track: PlaybackTrack) -> String {
        var components: [String] = []

        if let mediumFormat = track.mediumFormat?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ), !mediumFormat.isEmpty {
            if let discNumber = track.discNumber {
                components.append("\(mediumFormat) \(discNumber)")
            } else {
                components.append(mediumFormat)
            }
        } else if let discNumber = track.discNumber {
            components.append("DISC \(discNumber)")
        }

        if let trackNumber = track.trackNumber {
            components.append("TRACK \(trackNumber)")
        }

        return components.isEmpty ? "TRACK" : components.joined(separator: " / ").uppercased()
    }

    private func sourceTitle(_ item: PlaybackQueueItem) -> String {
        let source = sourceName(item.source)
        let format = audioFormatText(displayedAudioFormat(for: item))
        return [source, format]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var outputTitle: String {
        if let rendererName = controller.externalOutputDisplayName {
            return "UPnP • \(rendererName.uppercased())"
        }
        return [
            controller.outputDisplayName,
            controller.outputSampleRateText
        ]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private func displayedAudioFormat(
        for item: PlaybackQueueItem
    ) -> PlaybackAudioFormat? {
        if item.source.isNavidrome {
            return controller.preparedAudioFormat
        }
        return controller.preparedAudioFormat ?? item.track.audioFormat
    }

    private func sourceName(_ source: PlaybackSource) -> String {
        source.isNavidrome ? "Navidrome" : "This device"
    }

    private func audioFormatText(_ format: PlaybackAudioFormat?) -> String {
        guard let format else { return "" }

        var components = [format.codec.uppercased()]

        if let bitDepth = format.bitDepth {
            components.append("\(bitDepth) bit")
        }

        if format.sampleRate > 0 {
            let sampleRate = format.sampleRate >= 1_000
                ? String(format: "%.1f kHz", format.sampleRate / 1_000)
                : String(format: "%.0f Hz", format.sampleRate)
            components.append(sampleRate)
        }

        if let bitrate = format.bitrate, bitrate > 0 {
            components.append("\(Int((bitrate / 1_000).rounded())) kbps")
        }

        switch format.channelCount {
        case 1:
            components.append("MONO")
        case 2:
            components.append("STEREO")
        case let count where count > 2:
            components.append("\(count) CHANNELS")
        default:
            break
        }

        return components.joined(separator: " / ")
    }

    #if os(iOS)
    private let artworkSize: CGFloat = 132
    @ScaledMetric(relativeTo: .subheadline) private var transportRowHeight = 17.0
    private var expandedTransportHeight: CGFloat { 70 + max(0, transportRowHeight - 17) * 2 }
    private let releaseIdentityTopInset: CGFloat = 0
    #else
    private let artworkSize: CGFloat = 116
    private let expandedTransportHeight: CGFloat = 58
    private let releaseIdentityTopInset: CGFloat = -8
    #endif
    private let playerFooterInfoSpacing: CGFloat = 8

}

private struct RendererVolumeControl: View {
    @ObservedObject var controller: PlaybackController
    @State private var draftLevel = 0.5
    @State private var isAdjusting = false
    @State private var volumeUpdates = RendererVolumeUpdates()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Button {
                    Task {
                        await controller.setOutputMuted(
                            !(controller.outputVolumeState?.isMuted ?? false)
                        )
                    }
                } label: {
                    Image(
                        systemName: controller.outputVolumeState?.isMuted == true
                            ? "speaker.slash.fill" : "speaker.wave.2.fill"
                    )
                    .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(controller.outputVolumeState == nil)
                .accessibilityLabel(
                    controller.outputVolumeState?.isMuted == true
                        ? "Unmute network renderer" : "Mute network renderer"
                )

                Slider(
                    value: $draftLevel,
                    in: 0...1,
                    onEditingChanged: { editing in
                        isAdjusting = editing
                        if !editing {
                            volumeUpdates.sendFinalUpdate(draftLevel, send: controller.setOutputVolume)
                        }
                    }
                )
                .disabled(controller.outputVolumeState == nil)
                .accessibilityLabel("Network renderer volume")
                .accessibilityValue("\(Int((draftLevel * 100).rounded())) percent")

                Text("\(Int((draftLevel * 100).rounded()))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .trailing)
            }

            if let error = controller.outputVolumeErrorMessage {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .task(id: controller.externalOutputDisplayName) {
            await controller.refreshOutputVolume()
            synchronizeDraftLevel()
        }
        .onChange(of: controller.outputVolumeState) {
            guard !isAdjusting else { return }
            synchronizeDraftLevel()
        }
        .onChange(of: draftLevel) {
            guard isAdjusting else { return }
            volumeUpdates.scheduleLiveUpdate(draftLevel, send: controller.setOutputVolume)
        }
        .onDisappear {
            isAdjusting = false
            volumeUpdates.cancel()
        }
    }

    private func synchronizeDraftLevel() {
        if let level = controller.outputVolumeState?.level {
            draftLevel = level
        }
    }
}

@MainActor
final class RendererVolumeUpdates {
    private var task: Task<Void, Never>?
    private var pendingLiveLevel: Double?

    func scheduleLiveUpdate(_ level: Double, send: @escaping @MainActor (Double) async -> Void) {
        pendingLiveLevel = level
        guard task == nil else { return }
        task = Task {
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
            guard !Task.isCancelled, let level = pendingLiveLevel else { return }
            pendingLiveLevel = nil
            await send(level)
            finishUpdate(sent: level, send: send)
        }
    }

    func sendFinalUpdate(_ level: Double, send: @escaping @MainActor (Double) async -> Void) {
        cancel()
        task = Task {
            guard !Task.isCancelled else { return }
            await send(level)
            finishUpdate(sent: level, send: send)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        pendingLiveLevel = nil
    }

    private func finishUpdate(sent level: Double, send: @escaping @MainActor (Double) async -> Void) {
        // A release or view disappearance can cancel a send while it is suspended.
        guard !Task.isCancelled else { return }
        task = nil
        let nextLevel = pendingLiveLevel
        pendingLiveLevel = nil
        if let nextLevel, nextLevel != level {
            scheduleLiveUpdate(nextLevel, send: send)
        }
    }
}
