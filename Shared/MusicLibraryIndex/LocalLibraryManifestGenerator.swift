//
//  LocalLibraryManifestGenerator.swift
//  MusiCards Shared
//

#if os(macOS)
import Foundation

nonisolated struct LocalLibraryManifestGenerationSummary: Sendable {
    let indexedAlbumCount: Int
    let indexedTrackCount: Int
    let missingReleaseMBIDFolderCount: Int
    let unreadableFolderCount: Int
    let unreadableFilePaths: [String]
    let unreadableDirectoryPaths: [String]
    let missingReleaseMBIDFilePaths: [String]
    let indexWasUpdated: Bool

    var skippedFolderCount: Int { missingReleaseMBIDFolderCount + unreadableFolderCount }
    var totalAlbumCount: Int { indexedAlbumCount + skippedFolderCount }
    var skippedFileCount: Int { unreadableFilePaths.count + missingReleaseMBIDFilePaths.count }

    var skippedItemCount: Int { skippedFileCount + unreadableDirectoryPaths.count }

    var unreadableDirectoryWarning: String? {
        let count = unreadableDirectoryPaths.count
        guard count > 0 else { return nil }
        return "\(count) unreadable \(count == 1 ? "folder" : "folders") skipped"
    }

    var unreadableFileWarning: String? {
        let count = unreadableFilePaths.count
        guard count > 0 else { return nil }
        return "\(count) unreadable audio \(count == 1 ? "file" : "files") skipped"
    }

    var warningMessage: String? {
        var warnings: [String] = []
        if let missingReleaseMBIDFileWarning { warnings.append(missingReleaseMBIDFileWarning) }
        if let unreadableFileWarning { warnings.append(unreadableFileWarning) }
        if let unreadableDirectoryWarning { warnings.append(unreadableDirectoryWarning) }
        return warnings.isEmpty ? nil : warnings.joined(separator: " · ")
    }

    var missingReleaseMBIDFileWarning: String? {
        let count = missingReleaseMBIDFilePaths.count
        guard count > 0 else { return nil }
        return "\(count) audio \(count == 1 ? "file" : "files") skipped: missing Release MBID"
    }
}

enum LocalLibraryManifestGenerator {
    // Older indexes can attribute an untagged file to another track's release.
    // This revision invalidates that cache while retaining the same JSON fields.
    nonisolated static let currentIndexVersion = 3

    nonisolated static func generate(
        in rootURL: URL,
        metadataWorker: MetadataWorkerClient = MetadataWorkerClient(),
        progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> LocalLibraryManifestGenerationSummary {
        guard let executableURL = metadataWorker.executableURL,
              FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw MetadataWorkerClient.Failure.cannotStart
        }
        await progress("Finding audio files…")
        let scanTask = Task.detached(priority: .utility) {
            try LocalLibraryScanner.enumerateAudioFiles(in: rootURL)
        }
        let enumeration = try await withTaskCancellationHandler {
            try await scanTask.value
        } onCancel: {
            scanTask.cancel()
        }
        try Task.checkCancellation()

        let existingAlbums = loadExistingManifest(from: rootURL)
        let existingByFolder = Dictionary(grouping: existingAlbums, by: \.folderPath)
        let groupedCandidates = Dictionary(grouping: enumeration.files, by: folderPath)
        let folders = groupedCandidates.keys.sorted()
        // An implicit bookmark transfers the selected folder to the sandboxed
        // reader process. Ordinary paths still work where bookmarks are unavailable.
        let rootBookmark = try? rootURL.bookmarkData()
        var albums: [LocalLibraryManifestAlbum] = []
        var missingReleaseMBIDFolderCount = 0
        var unreadableFolderCount = 0
        var unreadableFilePaths: [String] = []
        var missingReleaseMBIDFilePaths: [String] = []

        for (index, folder) in folders.enumerated() {
            try Task.checkCancellation()
            let folderCandidates = (groupedCandidates[folder] ?? [])
                .sorted { $0.relativePath < $1.relativePath }
            await progress("Indexing folder \(index + 1) / \(folders.count)…")

            if let cached = existingByFolder[folder], isUnchanged(cached, candidates: folderCandidates) {
                albums.append(contentsOf: cached.sorted { $0.albumMBID < $1.albumMBID })
                continue
            }

            let scan = try await scanFiles(folderCandidates, maximumConcurrent: 4) { candidate in
                do {
                    return try await metadataWorker.read(MetadataWorkerRequest(
                        rootURL: rootURL, rootBookmark: rootBookmark, relativePath: candidate.relativePath,
                        fileSize: candidate.fileSize, modificationDate: candidate.modificationDate
                    ))
                } catch MetadataWorkerClient.Failure.timedOut {
                    await progress("Metadata reading timed out for \(candidate.relativePath). Skipping file.")
                    throw MetadataWorkerClient.Failure.timedOut
                }
            }
            unreadableFilePaths.append(contentsOf: scan.unreadablePaths)
            var filesByRelease: [String: [ScannedAudioFile]] = [:]
            for file in scan.files {
                let releaseMBID = file.releaseMBID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let releaseMBID, !releaseMBID.isEmpty {
                    filesByRelease[releaseMBID, default: []].append(file)
                } else {
                    missingReleaseMBIDFilePaths.append(file.relativePath)
                }
            }
            if scan.files.isEmpty {
                unreadableFolderCount += 1
            } else if filesByRelease.isEmpty {
                missingReleaseMBIDFolderCount += 1
            }
            for releaseMBID in filesByRelease.keys.sorted() {
                guard let files = filesByRelease[releaseMBID], let first = files.first else { continue }
                albums.append(makeAlbum(folderPath: folder, releaseMBID: releaseMBID, first: first, files: files))
            }
        }

        // Keep the compatibility report inside library.json so every client
        // can present the same identified/total album count without rescanning.
        let totalAlbumCount = albums.count + missingReleaseMBIDFolderCount + unreadableFolderCount
        for index in albums.indices { albums[index].libraryAlbumCount = totalAlbumCount }

        await progress("Writing library.json…")
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        let data = try encoder.encode(albums)
        let manifestURL = rootURL.appendingPathComponent(
            LocalLibraryManifestLoader.fileName
        )
        let existingData = try? Data(contentsOf: manifestURL)
        let indexWasUpdated = existingData != data
        if indexWasUpdated {
            try data.write(to: manifestURL, options: .atomic)
        }
        return LocalLibraryManifestGenerationSummary(
            indexedAlbumCount: albums.count,
            indexedTrackCount: albums.reduce(0) { $0 + $1.tracks.count },
            missingReleaseMBIDFolderCount: missingReleaseMBIDFolderCount,
            unreadableFolderCount: unreadableFolderCount,
            unreadableFilePaths: unreadableFilePaths,
            unreadableDirectoryPaths: enumeration.unreadableDirectoryPaths,
            missingReleaseMBIDFilePaths: missingReleaseMBIDFilePaths,
            indexWasUpdated: indexWasUpdated
        )
    }

    private nonisolated static func loadExistingManifest(
        from rootURL: URL
    ) -> [LocalLibraryManifestAlbum] {
        let url = rootURL.appendingPathComponent(LocalLibraryManifestLoader.fileName)
        guard let data = try? Data(contentsOf: url),
              let albums = try? JSONDecoder().decode(
                [LocalLibraryManifestAlbum].self,
                from: data
              ) else {
            return []
        }
        return albums
    }

    private nonisolated static func folderPath(
        for candidate: LocalAudioFileCandidate
    ) -> String {
        let folder = (candidate.relativePath as NSString).deletingLastPathComponent
        return folder.isEmpty ? "." : folder
    }

    private nonisolated static func isUnchanged(
        _ albums: [LocalLibraryManifestAlbum],
        candidates: [LocalAudioFileCandidate]
    ) -> Bool {
        guard albums.allSatisfy({
            $0.indexVersion == currentIndexVersion && !$0.albumMBID.isEmpty && !$0.tracks.isEmpty
        }), Set(albums.map { $0.albumMBID.lowercased() }).count == albums.count else { return false }
        let tracks = albums.flatMap(\.tracks)
        guard tracks.count == candidates.count else { return false }
        let tracksByFilename = Dictionary(
            tracks.map { ($0.filename, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard tracksByFilename.count == tracks.count else { return false }

        for candidate in candidates {
            let filename = (candidate.relativePath as NSString).lastPathComponent
            guard let track = tracksByFilename[filename],
                  track.fileSize == candidate.fileSize,
                  let oldNanoseconds = track.modifiedNS else {
                return false
            }
            let newNanoseconds = modificationNanoseconds(candidate.modificationDate)
            // File-provider timestamps can lose sub-millisecond precision when
            // they cross the JSON/Date boundary.
            if abs(oldNanoseconds - newNanoseconds) > 1_000_000 {
                return false
            }
        }
        return true
    }

    private nonisolated static func makeAlbum(
        folderPath: String,
        releaseMBID: String,
        first albumMetadata: ScannedAudioFile,
        files: [ScannedAudioFile]
    ) -> LocalLibraryManifestAlbum {
        let fallbackFolderName = folderPath == "."
            ? "Music"
            : (folderPath as NSString).lastPathComponent
        let fallbackArtist = folderPath == "."
            ? ""
            : ((folderPath as NSString).deletingLastPathComponent as NSString)
                .lastPathComponent

        return LocalLibraryManifestAlbum(
            indexVersion: currentIndexVersion,
            libraryAlbumCount: nil,
            albumName: albumMetadata.albumTitle.isEmpty
                ? fallbackFolderName
                : albumMetadata.albumTitle,
            artistName: albumMetadata.artist.isEmpty
                ? fallbackArtist
                : albumMetadata.artist,
            albumMBID: releaseMBID,
            releaseYear: albumMetadata.releaseYear,
            country: albumMetadata.country,
            label: albumMetadata.label,
            mediaFormat: albumMetadata.mediaFormat,
            folderPath: folderPath,
            tracks: files.map { file in
                LocalLibraryManifestTrack(
                    filename: (file.relativePath as NSString).lastPathComponent,
                    title: file.title,
                    trackMBID: file.recordingMBID,
                    releaseTrackMBID: file.releaseTrackMBID,
                    codec: file.codec,
                    bitDepth: file.bitDepth,
                    sampleRate: file.sampleRate,
                    bitrate: file.bitrate,
                    channels: file.channelCount,
                    fileSize: file.fileSize,
                    modifiedNS: modificationNanoseconds(file.modificationDate),
                    modifiedAt: file.modificationDate.ISO8601Format()
                )
            }
        )
    }

    private nonisolated enum FileScan: Sendable {
        case read(ScannedAudioFile)
        case unreadable(String)
    }

    private nonisolated static func scanFiles(
        _ candidates: [LocalAudioFileCandidate],
        maximumConcurrent: Int,
        readMetadata: @escaping @Sendable (LocalAudioFileCandidate) async throws -> ScannedAudioFile
    ) async throws -> (files: [ScannedAudioFile], unreadablePaths: [String]) {
        return try await withThrowingTaskGroup(
            of: (Int, FileScan).self
        ) { group in
            var nextIndex = 0
            var results = Array<FileScan?>(
                repeating: nil,
                count: candidates.count
            )

            func addNext() {
                guard nextIndex < candidates.count else { return }
                let index = nextIndex
                let candidate = candidates[index]
                nextIndex += 1
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        let file = try await readMetadata(candidate)
                        return (index, .read(file))
                    } catch MetadataWorkerClient.Failure.unreadable, MetadataWorkerClient.Failure.timedOut {
                        try Task.checkCancellation()
                        return (index, .unreadable(candidate.relativePath))
                    }
                }
            }

            for _ in 0..<min(maximumConcurrent, candidates.count) { addNext() }
            while let (index, result) = try await group.next() {
                try Task.checkCancellation()
                results[index] = result
                addNext()
            }
            var files: [ScannedAudioFile] = []
            var unreadablePaths: [String] = []
            for result in results.compactMap({ $0 }) {
                switch result {
                case .read(let file): files.append(file)
                case .unreadable(let path): unreadablePaths.append(path)
                }
            }
            return (files, unreadablePaths)
        }
    }

    private nonisolated static func modificationNanoseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000_000_000).rounded())
    }
}
#endif
