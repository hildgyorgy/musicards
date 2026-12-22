import Foundation

nonisolated protocol NavidromeIdentifying: Sendable {
    func identifyNavidrome(
        profile: NavidromeServerProfile,
        password: String
    ) async throws -> NavidromeServerIdentity
}

actor OpenSubsonicClient: NavidromeIdentifying {
    private let session: URLSession
    private let requestBuilder: OpenSubsonicRequestBuilder

    init(
        session: URLSession = .shared,
        requestBuilder: OpenSubsonicRequestBuilder = .init()
    ) {
        self.session = session
        self.requestBuilder = requestBuilder
    }

    func identifyNavidrome(
        profile: NavidromeServerProfile,
        password: String
    ) async throws -> NavidromeServerIdentity {
        let envelope = try await fetch(OpenSubsonicPingEnvelope.self) { salt in
            try requestBuilder.pingRequest(profile: profile, password: password, salt: salt)
        }
        return try NavidromeServerVerifier.identity(from: envelope.response)
    }

    func albumListPage(
        profile: NavidromeServerProfile,
        password: String,
        offset: Int,
        size: Int
    ) async throws -> [OpenSubsonicAlbum] {
        let envelope = try await fetch(OpenSubsonicAlbumListEnvelope.self) { salt in
            try requestBuilder.albumListRequest(
                profile: profile,
                password: password,
                salt: salt,
                offset: offset,
                size: size
            )
        }
        try validate(
            status: envelope.response.status,
            error: envelope.response.error
        )
        return envelope.response.albumList?.albums ?? []
    }

    func album(
        profile: NavidromeServerProfile,
        password: String,
        id: String
    ) async throws -> OpenSubsonicAlbum {
        let envelope = try await fetch(OpenSubsonicAlbumEnvelope.self) { salt in
            try requestBuilder.albumRequest(profile: profile, password: password, salt: salt, albumID: id)
        }
        try validate(
            status: envelope.response.status,
            error: envelope.response.error
        )
        guard let album = envelope.response.album else {
            throw NavidromeConnectionError.invalidResponse
        }
        return album
    }

    func song(
        profile: NavidromeServerProfile,
        password: String,
        id: String
    ) async throws -> OpenSubsonicSong {
        let envelope = try await fetch(OpenSubsonicSongEnvelope.self) { salt in
            try requestBuilder.songRequest(profile: profile, password: password, salt: salt, songID: id)
        }
        try validate(
            status: envelope.response.status,
            error: envelope.response.error
        )
        guard let song = envelope.response.song else {
            throw NavidromeConnectionError.invalidResponse
        }
        return song
    }

    private func fetch<Response: Decodable>(
        _ responseType: Response.Type,
        buildRequest: (String) throws -> URLRequest
    ) async throws -> Response {
        let salt = try OpenSubsonicAuthentication.makeSalt()
        let request = try buildRequest(salt)
        let (data, response) = try await session.data(for: request, delegate: NavidromeRedirectPolicy())

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NavidromeConnectionError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw NavidromeConnectionError.httpStatus(httpResponse.statusCode)
        }

        do {
            return try JSONDecoder().decode(responseType, from: data)
        } catch {
            throw NavidromeConnectionError.invalidResponse
        }
    }

    private func validate(
        status: OpenSubsonicStatus,
        error: OpenSubsonicServerError?
    ) throws {
        if status == .failed {
            throw NavidromeConnectionError.serverRejected(
                code: error?.code ?? -1,
                message: error?.message
            )
        }
    }
}
