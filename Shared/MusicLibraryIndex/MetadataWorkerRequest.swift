#if os(macOS)
import Foundation

nonisolated struct MetadataWorkerRequest: Codable, Sendable {
    let rootURL: URL
    let rootBookmark: Data?
    let relativePath: String
    let fileSize: Int64
    let modificationDate: Date
}
#endif
