#if DEBUG && (os(macOS) || os(iOS))
import Foundation
import XCTest
@testable import MusiCards

final class LibFLACRemoteAudioDecoderTests: XCTestCase {
    func testBridgeRejectsMissingCallbacksAndRepeatInitialization() throws {
        let read: MCPFLACReadCallback = { _, _, count in count?.pointee = 0; return 1 }
        let seek: MCPFLACSeekCallback = { _, _ in 0 }
        let tell: MCPFLACTellCallback = { _, offset in offset?.pointee = 0; return 0 }
        let length: MCPFLACLengthCallback = { _, size in size?.pointee = 0; return 0 }
        let eof: MCPFLACEofCallback = { _ in true }
        let write: MCPFLACWriteCallback = { _, _, _, _, _ in 0 }
        let metadata: MCPFLACMetadataCallback = { _, _, _, _, _ in }
        let error: MCPFLACErrorCallback = { _, _ in }
        for missing in 0..<9 {
            let context = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            context.initialize(to: 0)
            defer { context.deinitialize(count: 1); context.deallocate() }
            let decoder = try XCTUnwrap(MCPFLACDecoderCreate())
            defer { MCPFLACDecoderDestroy(decoder) }
            let status = MCPFLACDecoderInitialize(
                decoder, missing == 0 ? nil : read, missing == 1 ? nil : seek,
                missing == 2 ? nil : tell, missing == 3 ? nil : length,
                missing == 4 ? nil : eof, missing == 5 ? nil : write,
                missing == 6 ? nil : metadata, missing == 7 ? nil : error,
                missing == 8 ? nil : UnsafeMutableRawPointer(context)
            )
            XCTAssertEqual(status, -1, "Missing callback/context \(missing) must be rejected")
            // Rejection must leave the wrapper usable for a complete setup.
            XCTAssertEqual(MCPFLACDecoderInitialize(decoder, read, seek, tell, length, eof, write, metadata, error, context), 0)
            XCTAssertEqual(MCPFLACDecoderInitialize(decoder, read, seek, tell, length, eof, write, metadata, error, context), -1)
        }
    }

    func testFrameFormatMustMatchMetadataBeforePCMIsQueued() throws {
        let source = try makeSource(Data([0]))
        defer { source.cancel() }
        let context = LibFLACCallbackContext(source: source)
        context.setMetadata(sampleRate: 44_100, channels: 2, bitsPerSample: 16, totalSamples: 1)

        let samples: [Int32] = [1_024, -1_024]
        try samples.withUnsafeBufferPointer { pcm in
            let baseAddress = try XCTUnwrap(pcm.baseAddress)
            for (channels, bitsPerSample) in [(UInt32(1), UInt32(16)), (2, 24)] {
                XCTAssertEqual(context.write(
                    frameCount: 1, channels: channels, bitsPerSample: bitsPerSample,
                    interleavedSamples: baseAddress
                ), -1)
                XCTAssertFalse(context.hasPendingFrames)
                XCTAssertNotNil(context.takeError())
            }
            XCTAssertEqual(context.write(
                frameCount: 1, channels: 2, bitsPerSample: 16,
                interleavedSamples: baseAddress
            ), 0)
            XCTAssertTrue(context.hasPendingFrames)
            XCTAssertNil(context.takeError())
        }
    }

    func testMetadataAndSequential16BitDecodeFromRangeSource() throws {
        let fixture = try loadFixture(named: "remote-stereo-16")
        let source = try makeSource(fixture)
        let backend = try LibFLACPCMDecoderBackend(
            byteSource: source,
            startedAt: DispatchTime.now().uptimeNanoseconds
        )
        defer { backend.cancel() }

        XCTAssertEqual(backend.format.sampleRate, 44_100)
        XCTAssertEqual(backend.format.channelCount, 2)
        XCTAssertEqual(backend.bitsPerSample, 16)
        XCTAssertEqual(backend.frameCount, 308_700)

        var samples = [Float](repeating: 0, count: 2 * 4_096)
        let framesRead = try samples.withUnsafeMutableBytes { bytes in
            try backend.read(
                into: bytes.baseAddress!,
                frameCapacity: 4_096
            )
        }
        XCTAssertEqual(framesRead, 4_096)
        XCTAssertGreaterThan(samples.reduce(0) { $0 + abs($1) }, 0)
    }

    func testRemoteFLACContinuesDecodingAfterTransientRangeFailure() async throws {
        let fixture = try loadFixture(named: "remote-stereo-16")
        let loader = DataRangeLoader(data: fixture)
        let source = try loadSource(fixture, loader: loader)

        try await Task.detached {
            let backend = try LibFLACPCMDecoderBackend(
                byteSource: source,
                startedAt: DispatchTime.now().uptimeNanoseconds
            )
            defer { backend.cancel() }
            await loader.failNextRequest()
            // Read beyond the bytes libFLAC may already have buffered with metadata.
            let frameCapacity: UInt32 = 65_536
            var samples = [Float](repeating: 0, count: 2 * Int(frameCapacity))
            let frames = try samples.withUnsafeMutableBytes {
                try backend.read(into: $0.baseAddress!, frameCapacity: frameCapacity)
            }
            XCTAssertEqual(frames, frameCapacity)
            XCTAssertGreaterThan(samples.reduce(0) { $0 + abs($1) }, 0)
        }.value
        let failures = await loader.failureCount
        XCTAssertEqual(failures, 1)
    }

    func test24BitMetadataAndFloatConversion() throws {
        let fixture = try loadFixture(named: "remote-stereo-24")
        let source = try makeSource(fixture)
        let backend = try LibFLACPCMDecoderBackend(
            byteSource: source,
            startedAt: DispatchTime.now().uptimeNanoseconds
        )
        defer { backend.cancel() }

        XCTAssertEqual(backend.format.sampleRate, 96_000)
        XCTAssertEqual(backend.format.channelCount, 2)
        XCTAssertEqual(backend.bitsPerSample, 24)
        XCTAssertEqual(backend.frameCount, 838_036)

        var samples = [Float](repeating: 0, count: 2 * 16)
        let framesRead = try samples.withUnsafeMutableBytes { bytes in
            try backend.read(
                into: bytes.baseAddress!,
                frameCapacity: 16
            )
        }
        XCTAssertEqual(framesRead, 16)
        XCTAssertGreaterThan(abs(samples[0]), 0.0001)
        XCTAssertGreaterThan(abs(samples[1]), 0.0001)
    }

    func testAbsoluteForwardBackwardAndRepeatedSeek() throws {
        let fixture = try loadFixture(named: "remote-stereo-16")
        let source = try makeSource(fixture)
        let backend = try LibFLACPCMDecoderBackend(
            byteSource: source,
            startedAt: DispatchTime.now().uptimeNanoseconds
        )
        defer { backend.cancel() }

        for frame in [1_000, 100, 1_800, 24, 300_000, 512, 120_000] {
            try backend.seek(to: UInt64(frame))
            var samples = [Float](repeating: 0, count: 2)
            let framesRead = try samples.withUnsafeMutableBytes { bytes in
                try backend.read(
                    into: bytes.baseAddress!,
                    frameCapacity: 1
                )
            }
            XCTAssertEqual(framesRead, 1)
            let comparisonSource = try loadSource(
                try loadFixture(named: "remote-stereo-16")
            )
            let comparisonBackend = try LibFLACPCMDecoderBackend(
                byteSource: comparisonSource,
                startedAt: DispatchTime.now().uptimeNanoseconds
            )
            defer { comparisonBackend.cancel() }
            try comparisonBackend.seek(to: UInt64(frame))
            var expected = [Float](repeating: 0, count: 2)
            _ = try expected.withUnsafeMutableBytes { bytes in
                try comparisonBackend.read(
                    into: bytes.baseAddress!,
                    frameCapacity: 1
                )
            }
            XCTAssertEqual(samples, expected, "first PCM after seek to frame \(frame)")
        }
    }

    @MainActor
    func testDecodedPCMSeekResetsRendererTimeline() async throws {
        let fixture = try loadFixture(named: "remote-stereo-16")
        let source = try makeSource(fixture)
        let asset = RemotePlaybackAsset(
            source: .navidrome,
            providerItemID: "libflac-test",
            displayName: "libFLAC test",
            mediaSize: Int64(fixture.count),
            suffix: "flac",
            contentType: "audio/flac",
            byteSourceProvider: TestByteSourceProvider(source: source)
        )
        let item = PlaybackQueueItem(
            track: PlaybackTrack(
                id: asset.providerItemID, releaseTrackID: nil, recordingID: nil, releaseID: nil,
                title: "Test", artist: "Test", albumTitle: "Test", duration: nil, artworkData: nil
            ),
            source: .remoteAudio(asset)
        )
        let core = AudioUnitPlaybackCore()
        let generation = try await core.beginPreparation()
        let decodedPCM = try await core.decode(item, generation: generation)
        defer { decodedPCM.cancel() }

        try await decodedPCM.seek(to: 1_000)
        XCTAssertEqual(
            MCPPCMRendererCurrentFrame(decodedPCM.renderer),
            1_000
        )

        try await decodedPCM.seek(to: 100)
        XCTAssertEqual(
            MCPPCMRendererCurrentFrame(decodedPCM.renderer),
            100
        )
    }

    private func makeSource(_ data: Data) throws -> HTTPRandomAccessByteSource {
        try loadSource(data)
    }

    private func loadSource(_ data: Data, loader: DataRangeLoader? = nil) throws -> HTTPRandomAccessByteSource {
        try HTTPRandomAccessByteSource(
            baseRequest: URLRequest(
                url: URL(string: "https://example.invalid/libflac-test")!
            ),
            length: Int64(data.count),
            loader: loader ?? DataRangeLoader(data: data),
            chunkSize: 256,
            maximumCachedChunkCount: 8
        )
    }

    private func loadFixture(named name: String) throws -> Data {
        let bundle = Bundle(for: type(of: self))
        guard let url = bundle.url(
            forResource: name,
            withExtension: "flac"
        ) else {
            throw FixtureError.missing(name)
        }
        return try Data(contentsOf: url)
    }
}

private enum FixtureError: Error {
    case missing(String)
}

@MainActor
private final class TestByteSourceProvider:
    RemoteAudioByteSourceProviding, @unchecked Sendable
{
    let source: HTTPRandomAccessByteSource

    init(source: HTTPRandomAccessByteSource) {
        self.source = source
    }

    func makeByteSource() throws -> HTTPRandomAccessByteSource { source }
}

private actor DataRangeLoader: HTTPRangeLoading {
    let data: Data
    private var shouldFail = false
    private(set) var failureCount = 0

    init(data: Data) {
        self.data = data
    }

    func failNextRequest() { shouldFail = true }

    func load(
        request: URLRequest,
        start: Int64,
        end: Int64
    ) async throws -> HTTPRangeLoadResult {
        if shouldFail {
            shouldFail = false
            failureCount += 1
            throw URLError(.networkConnectionLost)
        }
        let range = Int(start)..<(Int(end) + 1)
        return HTTPRangeLoadResult(
            statusCode: 206,
            contentRange: "bytes \(start)-\(end)/\(data.count)",
            data: data.subdata(in: range),
            exceededLimit: false
        )
    }
}

#endif
