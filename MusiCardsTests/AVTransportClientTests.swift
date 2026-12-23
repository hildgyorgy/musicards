import Foundation
import Network
import XCTest
@testable import MusiCards

final class AVTransportClientTests: XCTestCase {
    func testTransportStateParsingPreservesUnknownAndAcceptsLowercase() {
        XCTAssertEqual(UPnPTransportState("playing"), .playing)
        XCTAssertEqual(UPnPTransportState("paused_playback"), .pausedPlayback)
        XCTAssertEqual(UPnPTransportState("NO_MEDIA_PRESENT"), .noMediaPresent)
        XCTAssertEqual(UPnPTransportState("VENDOR_STATE"), .unknown("VENDOR_STATE"))
    }

    func testSOAPTransportDoesNotFollowHTTPRedirects() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let ready = expectation(description: "loopback redirect server ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let response = request.contains("/unexpected")
                    ? "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    : "HTTP/1.1 307 Temporary Redirect\r\nLocation: /unexpected\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let transport = URLSessionUPnPHTTPTransport(session: session)
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port.rawValue)/control")!)
        request.httpMethod = "POST"
        request.httpBody = Data("test-body".utf8)
        let (_, response) = try await transport.data(for: request)
        XCTAssertEqual(response.statusCode, 307, "A redirect must not receive the SOAP request body")
    }
    func testSnapshotBuildsSOAPRequestsAndParsesRendererState() async throws {
        let transport = AVTransportTransportStub()
        let client = AVTransportClient(
            service: service,
            transport: transport
        )

        let snapshot = try await client.snapshot()

        XCTAssertEqual(snapshot.transport.state, .playing)
        XCTAssertEqual(snapshot.transport.status, "OK")
        XCTAssertEqual(snapshot.position.trackNumber, 2)
        XCTAssertEqual(snapshot.position.duration, 247)
        XCTAssertEqual(snapshot.position.relativeTime, 83)
        XCTAssertEqual(
            snapshot.position.trackURI,
            URL(string: "http://music.local/rest/stream?id=song-2")
        )

        let requests = await transport.requests()
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url, service.controlURL)
            XCTAssertTrue(request.value(forHTTPHeaderField: "SOAPAction")?.contains(
                service.serviceType
            ) == true)
            let body = try XCTUnwrap(
                request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
            )
            XCTAssertTrue(body.contains("<InstanceID>0</InstanceID>"))
        }
    }

    func testSOAPFaultIsPresentedAsRendererError() async {
        let transport = AVTransportTransportStub(faultStatusCode: 500)
        let client = AVTransportClient(service: service, transport: transport)

        do {
            _ = try await client.transportStatus()
            XCTFail("Expected SOAP fault")
        } catch {
            XCTAssertEqual(
                error as? AVTransportClientError,
                .soapFault(code: "701", description: "Transition not available")
            )
        }
    }

    func testPlayRejectsSOAPFaultEvenWhenHTTPStatusIs200() async {
        let transport = AVTransportTransportStub(faultStatusCode: 200)
        let client = AVTransportClient(service: service, transport: transport)

        do {
            try await client.play()
            XCTFail("Expected SOAP fault")
        } catch {
            XCTAssertEqual(
                error as? AVTransportClientError,
                .soapFault(code: "701", description: "Transition not available")
            )
        }
    }

    func testSeekRejectsInvalidPositionsBeforeSendingRequest() async {
        let transport = AVTransportTransportStub()
        let client = AVTransportClient(service: service, transport: transport)

        for position: TimeInterval in [-0.1, .nan, .infinity, -.infinity, Double(Int.max)] {
            do {
                try await client.seek(to: position)
                XCTFail("Expected invalid seek position for \(position)")
            } catch {
                XCTAssertEqual(error as? AVTransportClientError, .invalidSeekPosition)
            }
        }

        let requests = await transport.requests()
        XCTAssertTrue(requests.isEmpty)
    }

    func testTransportCommandsUseOrderedEscapedSOAPArguments() async throws {
        let transport = AVTransportTransportStub()
        let client = AVTransportClient(service: service, transport: transport)
        let streamURL = URL(
            string: "https://music.example/rest/stream?id=one&format=raw"
        )!

        try await client.setTransportURI(
            streamURL,
            metadata: "<DIDL-Lite><dc:title>A & B</dc:title></DIDL-Lite>"
        )
        try await client.setNextTransportURI(
            URL(string: "https://music.example/rest/stream?id=two")!,
            metadata: "<DIDL-Lite><dc:title>Next</dc:title></DIDL-Lite>"
        )
        try await client.play()
        try await client.pause()
        try await client.seek(to: 83)
        try await client.stop()

        let requests = await transport.requests()
        XCTAssertEqual(requests.count, 6)
        let bodies = try requests.map { request in
            try XCTUnwrap(
                request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
            )
        }
        XCTAssertTrue(
            bodies[0].contains(
                "<InstanceID>0</InstanceID><CurrentURI>https://music.example/rest/stream?id=one&amp;format=raw</CurrentURI>"
            )
        )
        XCTAssertTrue(
            bodies[0].contains(
                "&lt;DIDL-Lite&gt;&lt;dc:title&gt;A &amp; B&lt;/dc:title&gt;&lt;/DIDL-Lite&gt;"
            )
        )
        XCTAssertTrue(
            bodies[1].contains(
                "<NextURI>https://music.example/rest/stream?id=two</NextURI>"
            )
        )
        XCTAssertTrue(bodies[2].contains("<Speed>1</Speed>"))
        XCTAssertTrue(bodies[4].contains("<Unit>REL_TIME</Unit><Target>0:01:23</Target>"))
    }

    private var service: UPnPServiceDescriptor {
        UPnPServiceDescriptor(
            serviceType: "urn:schemas-upnp-org:service:AVTransport:2",
            serviceID: "urn:upnp-org:serviceId:AVTransport",
            controlURL: URL(string: "http://192.168.1.50/control")!,
            eventSubscriptionURL: nil,
            serviceDescriptionURL: nil
        )
    }
}

private actor AVTransportTransportStub: UPnPHTTPTransport {
    private var receivedRequests: [URLRequest] = []
    private let faultStatusCode: Int?

    init(faultStatusCode: Int? = nil) {
        self.faultStatusCode = faultStatusCode
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        receivedRequests.append(request)
        let action = request.value(forHTTPHeaderField: "SOAPAction") ?? ""
        let data: Data
        let statusCode: Int

        if let faultStatusCode {
            statusCode = faultStatusCode
            data = Data(
                """
                <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
                  <s:Body><s:Fault><detail><UPnPError>
                    <errorCode>701</errorCode>
                    <errorDescription>Transition not available</errorDescription>
                  </UPnPError></detail></s:Fault></s:Body>
                </s:Envelope>
                """.utf8
            )
        } else if action.contains("GetTransportInfo") {
            statusCode = 200
            data = Data(
                """
                <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
                  <s:Body><u:GetTransportInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:2">
                    <CurrentTransportState>PLAYING</CurrentTransportState>
                    <CurrentTransportStatus>OK</CurrentTransportStatus>
                    <CurrentSpeed>1</CurrentSpeed>
                  </u:GetTransportInfoResponse></s:Body>
                </s:Envelope>
                """.utf8
            )
        } else {
            statusCode = 200
            data = Data(
                """
                <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
                  <s:Body><u:GetPositionInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:2">
                    <Track>2</Track><TrackDuration>0:04:07</TrackDuration>
                    <RelTime>0:01:23</RelTime>
                    <TrackURI>http://music.local/rest/stream?id=song-2</TrackURI>
                  </u:GetPositionInfoResponse></s:Body>
                </s:Envelope>
                """.utf8
            )
        }

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: [:]
        )!
        return (data, response)
    }

    func requests() -> [URLRequest] {
        receivedRequests
    }
}
