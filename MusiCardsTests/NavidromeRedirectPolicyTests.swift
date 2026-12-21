import Foundation
import Network
import os
import XCTest
@testable import MusiCards

final class NavidromeRedirectPolicyTests: XCTestCase {
    func testDefaultRangeSourcesReuseConnectionAcrossSongs() async throws {
        let server = try await startRangeServer()
        defer { server.stop() }

        for (song, expected) in [("first", "abcd"), ("second", "wxyz")] {
            let source = try HTTPRandomAccessByteSource(
                baseRequest: URLRequest(url: server.url.appendingPathComponent(song)), length: 4
            )
            defer { source.cancel() }
            let data = try await Task.detached { try source.read(offset: 0, count: 4) }.value
            XCTAssertEqual(data, Data(expected.utf8))
        }
        XCTAssertEqual(server.connectionCount(), 1)
    }

    func testRangeLoaderStopsAtOneByteOverLimitBeforeResponseEnds() async throws {
        let server = try await startRangeServer()
        defer { server.stop() }

        let request = URLRequest(url: server.url.appendingPathComponent("oversized"))
        let result = try await URLSessionHTTPRangeLoader.shared.load(request: request, start: 0, end: 3)
        XCTAssertEqual(result.statusCode, 206)
        XCTAssertEqual(result.contentRange, "bytes 0-3/4")
        XCTAssertTrue(result.exceededLimit)
        XCTAssertEqual(result.data, Data("abcde".utf8))
    }

    func testCancellingIncompleteRangeLeavesOtherRequestsUsable() async throws {
        let partialResponse = expectation(description: "partial range sent")
        let server = try await startRangeServer(onPartialResponse: { partialResponse.fulfill() })
        defer { server.stop() }

        let request = URLRequest(url: server.url.appendingPathComponent("stalled"))
        let stalled = Task { try await URLSessionHTTPRangeLoader.shared.load(request: request, start: 0, end: 3) }
        defer { stalled.cancel() }
        await fulfillment(of: [partialResponse], timeout: 3)
        let otherRequest = URLRequest(url: server.url.appendingPathComponent("second"))
        async let other = URLSessionHTTPRangeLoader.shared.load(request: otherRequest, start: 0, end: 3)
        stalled.cancel()
        do {
            _ = try await stalled.value
            XCTFail("Expected the stalled request to be cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled, "\(error)")
        }
        let result = try await other
        XCTAssertEqual(result.data, Data("wxyz".utf8))
        XCTAssertFalse(result.exceededLimit)
    }

    private func startRangeServer(
        onPartialResponse: (@Sendable () -> Void)? = nil
    ) async throws -> (url: URL, stop: () -> Void, connectionCount: () -> Int) {
        let listener = try NWListener(using: .tcp, on: .any)
        let ready = expectation(description: "range server ready")
        let connections = OSAllocatedUnfairLock(initialState: [NWConnection]())
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { connection in
            connections.withLock { $0.append(connection) }
            connection.start(queue: .global())
            KeepAliveRangeFixture.receiveRequest(on: connection, onPartialResponse: onPartialResponse)
        }
        listener.start(queue: .global())
        let stop = {
            listener.cancel()
            connections.withLock { $0.forEach { $0.cancel() } }
        }
        await fulfillment(of: [ready], timeout: 3)
        do {
            let port = try XCTUnwrap(listener.port)
            let url = URL(string: "http://127.0.0.1:\(port.rawValue)")!
            return (url, stop, { connections.withLock { $0.count } })
        } catch {
            stop()
            throw error
        }
    }

    func testAllowsOnlySameOriginWithoutURLCredentials() {
        let original = URL(string: "https://music.example/rest/ping")!
        for target in ["https://music.example/rest/ping/", "https://MUSIC.example:443/other"] {
            XCTAssertTrue(NavidromeRedirectPolicy.allowsRedirect(from: original, to: URL(string: target)))
        }
        for target in ["http://music.example/rest/ping", "https://other.example/", "https://music.example:8443/",
                       "https://user:password@music.example/", "file:///tmp/music"] {
            XCTAssertFalse(NavidromeRedirectPolicy.allowsRedirect(from: original, to: URL(string: target)), target)
        }
        XCTAssertFalse(NavidromeRedirectPolicy.allowsRedirect(from: nil, to: original))
    }

    func testAPIAndRangeRequestsRejectCrossOrigin307And308() async throws {
        for status in [307, 308] {
            let listener = try NWListener(using: .tcp, on: .any)
            let ready = expectation(description: "redirect server ready")
            listener.stateUpdateHandler = { state in
                if case .ready = state { ready.fulfill() }
            }
            listener.newConnectionHandler = { connection in
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                    // A different port is a different origin. No listener is
                    // needed there: following this redirect would fail the test.
                    let reply = "HTTP/1.1 \(status) Redirect\r\nLocation: http://127.0.0.1:1/leaked\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            listener.start(queue: .global())
            defer { listener.cancel() }
            await fulfillment(of: [ready], timeout: 3)
            let port = try XCTUnwrap(listener.port)
            let baseURL = URL(string: "http://127.0.0.1:\(port.rawValue)")!
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let client = OpenSubsonicClient(session: session)
            do {
                _ = try await client.identifyNavidrome(
                    profile: NavidromeServerProfile(name: "Test", baseURL: baseURL, username: "listener"),
                    password: "test-only", allowsInsecureLocalHTTP: true
                )
                XCTFail("Expected rejected redirect")
            } catch {
                guard case NavidromeConnectionError.httpStatus(let received) = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
                XCTAssertEqual(received, status)
            }
            var request = URLRequest(url: baseURL.appendingPathComponent("stream"))
            request.httpMethod = "POST"
            request.httpBody = Data("u=test&t=test&s=test".utf8)
            let result = try await URLSessionHTTPRangeLoader.shared.load(request: request, start: 0, end: 3)
            XCTAssertEqual(result.statusCode, status)
            XCTAssertTrue(result.data.isEmpty)
        }
    }
}

private nonisolated enum KeepAliveRangeFixture {
    static func receiveRequest(
        on connection: NWConnection,
        buffered: Data = Data(),
        onPartialResponse: (@Sendable () -> Void)?
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            guard let data, !isComplete, error == nil else {
                connection.cancel()
                return
            }
            let request = buffered + data
            guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if request.count < 16_384 {
                    receiveRequest(on: connection, buffered: request, onPartialResponse: onPartialResponse)
                }
                else { connection.cancel() }
                return
            }
            let headers = String(decoding: request, as: UTF8.self)
            let body: String
            let contentLength: Int
            switch headers.split(separator: " ").dropFirst().first {
            case "/oversized":
                // Send enough for URLSession to emit a data callback while the
                // server still owes more bytes under Content-Length.
                body = "abcde" + String(repeating: "x", count: 64 * 1024)
                contentLength = 128 * 1024
            case "/stalled":
                body = "a"
                contentLength = 4
            case "/first":
                body = "abcd"
                contentLength = 4
            default:
                body = "wxyz"
                contentLength = 4
            }
            let reply = """
            HTTP/1.1 206 Partial Content\r
            Content-Range: bytes 0-3/4\r
            Content-Length: \(contentLength)\r
            Connection: keep-alive\r
            \r
            \(body)
            """
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { error in
                if error != nil {
                    connection.cancel()
                } else if body.utf8.count == contentLength {
                    receiveRequest(on: connection, onPartialResponse: onPartialResponse)
                } else {
                    onPartialResponse?()
                }
            })
        }
    }
}
