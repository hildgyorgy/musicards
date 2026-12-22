#if DEBUG && os(macOS)
import Foundation
import XCTest
@testable import MusiCards

final class RemoteAudioFileDecoderTests: XCTestCase {
    @MainActor
    func testProductionRemoteDecoderPrimesCallbackBackedPCM() async throws {
        let wave = makePCM16Wave(sampleRate: 8_000, seconds: 2)
        let loader = DataRangeLoader(data: wave)
        let byteSource = try HTTPRandomAccessByteSource(
            baseRequest: URLRequest(
                url: URL(string: "https://example.invalid/rest/stream")!
            ),
            length: Int64(wave.count),
            loader: loader,
            chunkSize: 4_096,
            maximumCachedChunkCount: 8
        )
        let asset = RemotePlaybackAsset(
            source: .navidrome,
            providerItemID: "debug-wave",
            displayName: "NAVIDROME",
            mediaSize: Int64(wave.count),
            suffix: "wav",
            contentType: "audio/wav",
            byteSourceProvider: RemoteByteSourceProviderStub(
                source: byteSource
            )
        )

        let decodedPCM = try await Task.detached {
            try RemoteAudioFileDecoder.decode(
                asset: asset,
                byteSource: byteSource
            )
        }.value
        defer { decodedPCM.cancel() }

        XCTAssertTrue(decodedPCM.isRemote)
        XCTAssertEqual(decodedPCM.sampleRate, 8_000)
        XCTAssertEqual(decodedPCM.channelCount, 1)
        XCTAssertEqual(decodedPCM.frameCount, 16_000)
        XCTAssertGreaterThan(byteSource.statistics.networkByteCount, 0)
        XCTAssertLessThanOrEqual(
            byteSource.statistics.networkByteCount,
            Int64(wave.count)
        )
    }

    func testExistingLocalDecoderStillProducesPCM() async throws {
        let wave = makePCM16Wave(sampleRate: 8_000, seconds: 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "musicards-local-decoder-\(UUID().uuidString).wav"
        )
        try wave.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }

        let decodedPCM = try await Task.detached {
            try LocalAudioFileDecoder.decode(url: url)
        }.value
        defer { decodedPCM.cancel() }

        XCTAssertFalse(decodedPCM.isRemote)
        XCTAssertEqual(decodedPCM.sampleRate, 8_000)
        XCTAssertEqual(decodedPCM.channelCount, 1)
        XCTAssertEqual(decodedPCM.frameCount, 16_000)
    }

    @MainActor
    func testRemotePreparationRebuildsDecoderOnceWithRefreshedLength() async throws {
        let wave = makePCM16Wave(sampleRate: 8_000, seconds: 2)
        let actualSize = Int64(wave.count)
        let loader = DataRangeLoader(data: wave)
        let stale = try makeByteSource(length: actualSize - 1, loader: loader)
        let fresh = try makeByteSource(length: actualSize, loader: loader)
        let provider = RemoteByteSourceProviderStub(source: stale)
        provider.refresh = { _ in
            self.makeAsset(source: fresh, provider: RemoteByteSourceProviderStub(source: fresh))
        }
        let core = AudioUnitPlaybackCore()
        let generation = try await core.beginPreparation()
        let decoded = try await core.decode(makeItem(makeAsset(source: stale, provider: provider)), generation: generation)
        defer { decoded.cancel() }

        XCTAssertEqual(provider.requestedSizes, [actualSize])
        XCTAssertTrue(decoded.remoteByteSource === fresh)
        XCTAssertEqual(decoded.frameCount, 16_000)
    }

    @MainActor
    func testSecondSizeMismatchDoesNotRefreshAgain() async throws {
        let wave = makePCM16Wave(sampleRate: 8_000, seconds: 2)
        let actualSize = Int64(wave.count)
        let loader = DataRangeLoader(data: wave)
        let stale = try makeByteSource(length: actualSize - 1, loader: loader)
        let stillStale = try makeByteSource(length: actualSize - 2, loader: loader)
        let provider = RemoteByteSourceProviderStub(source: stale)
        let replacement = RemoteByteSourceProviderStub(source: stillStale)
        provider.refresh = { _ in self.makeAsset(source: stillStale, provider: replacement) }
        let core = AudioUnitPlaybackCore()
        let generation = try await core.beginPreparation()

        do {
            _ = try await core.decode(makeItem(makeAsset(source: stale, provider: provider)), generation: generation)
            XCTFail("Expected the size mismatch to reach the player")
        } catch {
            XCTAssertEqual(error as? HTTPRandomAccessByteSourceError, .fileSizeMismatch(actual: actualSize))
        }
        XCTAssertEqual(provider.requestedSizes, [actualSize])
        XCTAssertTrue(replacement.requestedSizes.isEmpty)
    }

    @MainActor
    func testStopCancelsSongRefreshDuringPreparation() async throws {
        let wave = makePCM16Wave(sampleRate: 8_000, seconds: 2)
        let stale = try makeByteSource(length: Int64(wave.count) - 1, loader: DataRangeLoader(data: wave))
        let provider = RemoteByteSourceProviderStub(source: stale)
        let started = expectation(description: "Song refresh started")
        let cancelled = expectation(description: "Song refresh cancelled")
        provider.refresh = { _ in
            started.fulfill()
            do {
                try await Task.sleep(for: .seconds(30))
            } catch is CancellationError {
                cancelled.fulfill()
                throw CancellationError()
            }
            return nil
        }
        let core = AudioUnitPlaybackCore()
        let generation = try await core.beginPreparation()
        let item = makeItem(makeAsset(source: stale, provider: provider))
        let decode = Task { try await core.decode(item, generation: generation) }
        defer { decode.cancel() }

        await fulfillment(of: [started], timeout: 2)
        await core.stop()
        await fulfillment(of: [cancelled], timeout: 2)
        do {
            _ = try await decode.value
            XCTFail("Stopped preparation unexpectedly completed")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    @MainActor
    func testStopCancelsRangeReadDuringPreparation() async throws {
        let wave = makePCM16Wave(sampleRate: 8_000, seconds: 2)
        let started = expectation(description: "Initial Range request started")
        let cancelled = expectation(description: "Range request cancelled")
        let loader = DataRangeLoader(data: wave, beforeLoad: {
            started.fulfill()
            do {
                try await Task.sleep(for: .seconds(10))
            } catch is CancellationError {
                cancelled.fulfill()
                throw CancellationError()
            }
        })
        let source = try makeByteSource(length: Int64(wave.count), loader: loader)
        let core = AudioUnitPlaybackCore()
        let generation = try await core.beginPreparation()
        let item = makeItem(makeAsset(source: source, provider: RemoteByteSourceProviderStub(source: source)))
        let decode = Task { try await core.decode(item, generation: generation) }
        defer { decode.cancel() }

        await fulfillment(of: [started], timeout: 2)
        await core.stop()
        await fulfillment(of: [cancelled], timeout: 2)
        do {
            _ = try await decode.value
            XCTFail("Stopped preparation unexpectedly completed")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    private func makeByteSource(length: Int64, loader: DataRangeLoader) throws -> HTTPRandomAccessByteSource {
        try HTTPRandomAccessByteSource(
            baseRequest: URLRequest(url: URL(string: "https://example.invalid/rest/stream")!),
            length: length, loader: loader, chunkSize: 4_096
        )
    }

    @MainActor
    private func makeAsset(
        source: HTTPRandomAccessByteSource, provider: RemoteByteSourceProviderStub
    ) -> RemotePlaybackAsset {
        RemotePlaybackAsset(
            source: .navidrome, providerItemID: "test-wave", displayName: "NAVIDROME",
            mediaSize: source.length, suffix: "wav", contentType: "audio/wav", byteSourceProvider: provider
        )
    }

    @MainActor
    private func makeItem(_ asset: RemotePlaybackAsset) -> PlaybackQueueItem {
        PlaybackQueueItem(
            track: PlaybackTrack(
                id: asset.providerItemID, releaseTrackID: nil, recordingID: nil, releaseID: nil,
                title: "Test", artist: "Test Artist", albumTitle: "Test Album", duration: nil, artworkData: nil
            ),
            source: .remoteAudio(asset)
        )
    }

    private func makePCM16Wave(sampleRate: Int, seconds: Int) -> Data {
        let frameCount = sampleRate * seconds
        let dataByteCount = frameCount * MemoryLayout<Int16>.size
        var data = Data()
        data.appendASCII("RIFF")
        data.appendLittleEndian(UInt32(36 + dataByteCount))
        data.appendASCII("WAVE")
        data.appendASCII("fmt ")
        data.appendLittleEndian(UInt32(16))
        data.appendLittleEndian(UInt16(1))
        data.appendLittleEndian(UInt16(1))
        data.appendLittleEndian(UInt32(sampleRate))
        data.appendLittleEndian(UInt32(sampleRate * 2))
        data.appendLittleEndian(UInt16(2))
        data.appendLittleEndian(UInt16(16))
        data.appendASCII("data")
        data.appendLittleEndian(UInt32(dataByteCount))
        for frame in 0..<frameCount {
            let sample = Int16(
                sin(Double(frame) * 2 * .pi * 440 / Double(sampleRate))
                    * Double(Int16.max / 4)
            )
            data.appendLittleEndian(UInt16(bitPattern: sample))
        }
        return data
    }
}

@MainActor
private final class RemoteByteSourceProviderStub:
    RemoteAudioByteSourceProviding
{
    private let source: HTTPRandomAccessByteSource
    private(set) var requestedSizes = [Int64]()
    var refresh: ((Int64) async throws -> RemotePlaybackAsset?)?

    init(source: HTTPRandomAccessByteSource) {
        self.source = source
    }

    func makeByteSource() throws -> HTTPRandomAccessByteSource {
        source
    }

    func refreshedAsset(reportedSize: Int64) async throws -> RemotePlaybackAsset? {
        requestedSizes.append(reportedSize)
        return try await refresh?(reportedSize)
    }
}

private actor DataRangeLoader: HTTPRangeLoading {
    private let data: Data
    private let beforeLoad: (@Sendable () async throws -> Void)?
    private var requests = 0

    init(data: Data, beforeLoad: (@Sendable () async throws -> Void)? = nil) {
        self.data = data
        self.beforeLoad = beforeLoad
    }

    func load(
        request: URLRequest,
        start: Int64,
        end: Int64
    ) async throws -> HTTPRangeLoadResult {
        requests += 1
        try await beforeLoad?()
        let range = Int(start)..<(Int(end) + 1)
        return HTTPRangeLoadResult(
            statusCode: 206,
            contentRange: "bytes \(start)-\(end)/\(data.count)",
            data: data.subdata(in: range),
            exceededLimit: false
        )
    }

    func requestCount() -> Int {
        requests
    }
}

private extension Data {
    mutating func appendASCII(_ value: String) {
        append(contentsOf: value.utf8)
    }

    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}
#endif
