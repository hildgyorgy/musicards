import Darwin
import Foundation

@main
enum MetadataWorkerMain {
    static func main() async {
        signal(SIGTERM, SIG_DFL)
        do {
            let request = try JSONDecoder().decode(
                MetadataWorkerRequest.self, from: FileHandle.standardInput.readDataToEndOfFile()
            )
            let result = try await read(request)
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(result))
        } catch {
            exit(EXIT_FAILURE)
        }
    }

    private static func read(_ request: MetadataWorkerRequest) async throws -> ScannedAudioFile {
        var stale = false
        let root = try request.rootBookmark.map {
            try URL(
                resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale
            )
        } ?? request.rootURL
        defer { if request.rootBookmark != nil { root.stopAccessingSecurityScopedResource() } }
        return try await LocalLibraryScanner.readMetadata(from: LocalAudioFileCandidate(
            url: root.appendingPathComponent(request.relativePath),
            relativePath: request.relativePath,
            fileSize: request.fileSize,
            modificationDate: request.modificationDate
        ))
    }
}
