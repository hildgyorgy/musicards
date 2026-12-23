//
//  LocalLibraryModels.swift
//  MusiCards
//

import Foundation
import SwiftData

@Model
final class LocalLibraryRootRecord {
    @Attribute(.unique) var id: String
    var displayName: String
    var bookmarkData: Data
    var lastScanDate: Date?
    var identifiedAlbumCount: Int?
    var totalAlbumCount: Int?

    init(
        id: String = UUID().uuidString,
        displayName: String,
        bookmarkData: Data,
        lastScanDate: Date? = nil,
        identifiedAlbumCount: Int? = nil,
        totalAlbumCount: Int? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.lastScanDate = lastScanDate
        self.identifiedAlbumCount = identifiedAlbumCount
        self.totalAlbumCount = totalAlbumCount
    }
}

@Model
final class LocalAudioFileRecord {
    @Attribute(.unique) var id: String
    var rootID: String
    var relativePath: String
    var fileSize: Int64
    var modificationDate: Date

    var title: String
    var artist: String
    var albumTitle: String
    var releaseMBID: String?
    var recordingMBID: String?
    var releaseTrackMBID: String?

    var codec: String
    var bitDepth: Int?
    var sampleRate: Double
    var bitrate: Double?
    var channelCount: Int
    var duration: TimeInterval?

    init(rootID: String, scanned: ScannedAudioFile) {
        self.id = Self.makeID(rootID: rootID, relativePath: scanned.relativePath)
        self.rootID = rootID
        self.relativePath = scanned.relativePath
        self.fileSize = scanned.fileSize
        self.modificationDate = scanned.modificationDate
        self.title = scanned.title
        self.artist = scanned.artist
        self.albumTitle = scanned.albumTitle
        self.releaseMBID = scanned.releaseMBID
        self.recordingMBID = scanned.recordingMBID
        self.releaseTrackMBID = scanned.releaseTrackMBID
        self.codec = scanned.codec
        self.bitDepth = scanned.bitDepth
        self.sampleRate = scanned.sampleRate
        self.bitrate = scanned.bitrate
        self.channelCount = scanned.channelCount
        self.duration = scanned.duration
    }

    func update(from scanned: ScannedAudioFile) {
        if !relativePath.utf8.elementsEqual(scanned.relativePath.utf8) { relativePath = scanned.relativePath }
        if fileSize != scanned.fileSize { fileSize = scanned.fileSize }
        if modificationDate != scanned.modificationDate { modificationDate = scanned.modificationDate }
        if title != scanned.title { title = scanned.title }
        if artist != scanned.artist { artist = scanned.artist }
        if albumTitle != scanned.albumTitle { albumTitle = scanned.albumTitle }
        if releaseMBID != scanned.releaseMBID { releaseMBID = scanned.releaseMBID }
        if recordingMBID != scanned.recordingMBID { recordingMBID = scanned.recordingMBID }
        if releaseTrackMBID != scanned.releaseTrackMBID { releaseTrackMBID = scanned.releaseTrackMBID }
        if codec != scanned.codec { codec = scanned.codec }
        if bitDepth != scanned.bitDepth { bitDepth = scanned.bitDepth }
        if sampleRate != scanned.sampleRate { sampleRate = scanned.sampleRate }
        if bitrate != scanned.bitrate { bitrate = scanned.bitrate }
        if channelCount != scanned.channelCount { channelCount = scanned.channelCount }
        if duration != scanned.duration { duration = scanned.duration }
    }

    static func makeID(rootID: String, relativePath: String) -> String {
        "\(rootID)::\(relativePath)"
    }
}

nonisolated struct LocalAudioFileSnapshot: Identifiable, Sendable {
    let id: String
    let rootID: String
    let relativePath: String
    let title: String
    let artist: String
    let albumTitle: String
    let releaseMBID: String?
    let recordingMBID: String?
    let releaseTrackMBID: String?
    let codec: String
    let bitDepth: Int?
    let sampleRate: Double
    let bitrate: Double?
    let channelCount: Int
    let duration: TimeInterval?

    init(
        id: String,
        rootID: String,
        relativePath: String,
        title: String,
        artist: String,
        albumTitle: String,
        releaseMBID: String?,
        recordingMBID: String?,
        releaseTrackMBID: String?,
        codec: String = "",
        bitDepth: Int? = nil,
        sampleRate: Double = 0,
        bitrate: Double? = nil,
        channelCount: Int = 0,
        duration: TimeInterval? = nil
    ) {
        self.id = id
        self.rootID = rootID
        self.relativePath = relativePath
        self.title = title
        self.artist = artist
        self.albumTitle = albumTitle
        self.releaseMBID = releaseMBID
        self.recordingMBID = recordingMBID
        self.releaseTrackMBID = releaseTrackMBID
        self.codec = codec
        self.bitDepth = bitDepth
        self.sampleRate = sampleRate
        self.bitrate = bitrate
        self.channelCount = channelCount
        self.duration = duration
    }

    init(_ record: LocalAudioFileRecord) {
        id = record.id
        rootID = record.rootID
        relativePath = record.relativePath
        title = record.title
        artist = record.artist
        albumTitle = record.albumTitle
        releaseMBID = record.releaseMBID
        recordingMBID = record.recordingMBID
        releaseTrackMBID = record.releaseTrackMBID
        codec = record.codec
        bitDepth = record.bitDepth
        sampleRate = record.sampleRate
        bitrate = record.bitrate
        channelCount = record.channelCount
        duration = record.duration
    }
}

nonisolated struct LocalLibrarySummary: Equatable, Sendable {
    var folderCount = 0
    var releaseCount = 0
    var trackCount = 0
    var identifiedAlbumCount = 0
    var totalAlbumCount: Int?
}
