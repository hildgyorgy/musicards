import Foundation

/// Keeps OpenSubsonic authentication inside the Navidrome layer. The playback
/// engine receives only a byte-source factory, never credentials or an
/// authenticated request URL.
@MainActor
final class NavidromeRemoteAudioByteSourceProvider:
    RemoteAudioByteSourceProviding
{
    private let connection: any NavidromeCatalogConnectionProviding
    private let client: any OpenSubsonicCatalogClientProtocol
    private let songID: String
    private let mediaSize: Int64

    init(
        connection: any NavidromeCatalogConnectionProviding,
        client: any OpenSubsonicCatalogClientProtocol,
        songID: String,
        mediaSize: Int64
    ) {
        self.connection = connection
        self.client = client
        self.songID = songID
        self.mediaSize = mediaSize
    }

    func makeByteSource() throws -> HTTPRandomAccessByteSource {
        let credentials = try connection.catalogCredentials()
        let salt = try OpenSubsonicAuthentication.makeSalt()
        let request = try OpenSubsonicRequestBuilder().streamRequest(
            profile: credentials.profile,
            password: credentials.password,
            salt: salt,
            songID: songID
        )
        return try HTTPRandomAccessByteSource(
            baseRequest: request,
            length: mediaSize
        )
    }

    func refreshedAsset(reportedSize: Int64) async throws -> RemotePlaybackAsset? {
        let credentials = try connection.catalogCredentials()
        let song: OpenSubsonicSong
        do {
            song = try await client.song(
                profile: credentials.profile, password: credentials.password, id: songID
            )
        } catch NavidromeConnectionError.serverRejected(let code, _) {
            throw HTTPRandomAccessByteSourceError.navidromeAPIError(code: code)
        }
        try Task.checkCancellation()
        guard let current = try? connection.catalogCredentials(),
              current.profile == credentials.profile,
              current.password == credentials.password,
              song.id == songID,
              let size = song.size, size > 0, size == reportedSize else { return nil }
        return Self.playbackAsset(for: song, size: size, connection: connection, client: client)
    }

    static func playbackAsset(
        for song: OpenSubsonicSong,
        size: Int64,
        connection: any NavidromeCatalogConnectionProviding,
        client: any OpenSubsonicCatalogClientProtocol
    ) -> RemotePlaybackAsset {
        RemotePlaybackAsset(
            source: .navidrome,
            providerItemID: song.id,
            displayName: "NAVIDROME",
            mediaSize: size,
            suffix: song.suffix,
            contentType: song.contentType,
            byteSourceProvider: Self(connection: connection, client: client, songID: song.id, mediaSize: size)
        )
    }
}
