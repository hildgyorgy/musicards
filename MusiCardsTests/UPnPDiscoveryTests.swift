import Darwin
import Foundation
import XCTest
@testable import MusiCards

final class UPnPDiscoveryTests: XCTestCase {
    func testCancellingSSDPDiscoveryInterruptsTheSocketWait() async throws {
        // A loopback socket with no reply keeps the SSDP receive window open.
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { return XCTFail("Loopback UDP socket unavailable") }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return XCTFail("Could not bind the loopback test socket") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(socket, $0, &length)
            }
        }
        guard named == 0 else { return XCTFail("Could not read the loopback test port") }

        let service = SSDPDiscoveryService(multicastPort: UInt16(bigEndian: address.sin_port))
        let discovery = Task {
            try await service.discover(timeout: 15, mode: .unicast(hosts: ["127.0.0.1"]))
        }
        let didSend = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                // Wait for both rounds of three search requests before cancelling.
                var descriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
                var buffer = [UInt8](repeating: 0, count: 512)
                for _ in 0..<6 {
                    guard poll(&descriptor, 1, 2_000) == 1,
                          recv(socket, &buffer, buffer.count, MSG_DONTWAIT) > 0 else {
                        continuation.resume(returning: false)
                        return
                    }
                }
                continuation.resume(returning: true)
            }
        }
        let cancelledAt = ContinuousClock.now
        discovery.cancel()
        XCTAssertTrue(didSend, "Discovery must reach its receive window")
        do {
            _ = try await discovery.value
            XCTFail("Discovery should throw CancellationError")
        } catch is CancellationError {
            XCTAssertLessThan(cancelledAt.duration(to: .now), .seconds(2))
        }
    }

    func testDeviceServicesCannotEscapeDiscoveredHost() throws {
        let deviceURL = URL(string: "http://192.168.1.50/device.xml")!
        func description(base: String = "", control: String) -> Data {
            Data("""
            <root>\(base)<device>
            <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
            <serviceList><service>
            <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
            <controlURL>\(control)</controlURL>
            </service></serviceList></device></root>
            """.utf8)
        }
        for control in ["https://attacker.example/control", "http://192.168.1.99/control", "file:///tmp/control", "http://user:password@192.168.1.50/control"] {
            XCTAssertThrowsError(try UPnPDeviceDescriptionParser.parse(description(control: control), descriptionURL: deviceURL))
        }
        XCTAssertThrowsError(try UPnPDeviceDescriptionParser.parse(
            description(base: "<URLBase>https://attacker.example/</URLBase>", control: "control"), descriptionURL: deviceURL
        ))
        let renderer = try UPnPDeviceDescriptionParser.parse(
            description(control: "http://192.168.1.50:49152/control"), descriptionURL: deviceURL
        )
        XCTAssertEqual(renderer.avTransport.controlURL.port, 49152)
    }

    func testSSDPRejectsPublicAndNonHTTPDescriptionLocations() {
        for location in ["https://attacker.example/device.xml", "http://10.0.0.1.evil.example/device.xml", "file:///tmp/device.xml"] {
            let response = Data("HTTP/1.1 200 OK\r\nLOCATION: \(location)\r\n\r\n".utf8)
            XCTAssertThrowsError(try SSDPResponseParser.parse(response))
        }
    }
    @MainActor
    func testSameRendererWithNewEndpointRefreshesTransportClients() async throws {
        let transport = EndpointRefreshTransport()
        let engine = UPnPPlaybackEngine(
            streamURLProvider: NavidromeRendererStreamURLProvider(
                connection: UnusedRendererConnection()
            ),
            clientFactory: { AVTransportClient(service: $0, transport: transport) }
        )
        let first = makeRenderer(id: "uuid:stable", host: "192.168.1.50:3000")
        let refreshed = makeRenderer(id: "uuid:stable", host: "192.168.1.50:4000")
        engine.configure(renderer: first)
        _ = try await engine.rendererSnapshot()
        engine.configure(renderer: refreshed)
        _ = try await engine.rendererSnapshot()

        let ports = await transport.ports()
        // Adoption snapshots also ask GetMediaInfo to detect renderer-owned playlists.
        XCTAssertEqual(ports, [3000, 3000, 3000, 4000, 4000, 4000])
    }

    @MainActor
    func testReselectingSameRendererWithNewEndpointNotifiesResolution() {
        let suiteName = "UPnPDiscoveryTests.endpointRefresh.\(UUID())"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let browser = UPnPRendererBrowser(userDefaults: defaults)
        var selectionChanges = 0
        var resolutions = 0
        browser.selectionCommitHandler = { selectionChanges += 1 }
        browser.selectedRendererResolvedHandler = { resolutions += 1 }
        browser.selectImmediately(makeRenderer(id: "uuid:stable", host: "192.168.1.50:3000"))
        browser.selectImmediately(makeRenderer(id: "uuid:stable", host: "192.168.1.50:4000"))

        XCTAssertEqual(selectionChanges, 1)
        XCTAssertEqual(resolutions, 1)
        XCTAssertEqual(browser.selectedRenderer?.avTransport.controlURL.port, 4000)
    }

    @MainActor
    func testImmediateOutputSelectionPersistsAndCanReturnToSystemAudio() {
        let suiteName = "UPnPDiscoveryTests.immediateSelection"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let browser = UPnPRendererBrowser(userDefaults: defaults)
        let renderer = makeRenderer(id: "uuid:immediate", host: "192.168.1.50")
        var selectionChangeCount = 0
        browser.selectionCommitHandler = { selectionChangeCount += 1 }

        browser.selectImmediately(renderer)
        XCTAssertTrue(browser.isSelected(renderer))
        XCTAssertEqual(browser.selectedRendererDisplayName, renderer.friendlyName)
        XCTAssertEqual(selectionChangeCount, 1)

        browser.selectImmediately(renderer)
        XCTAssertEqual(selectionChangeCount, 1)

        browser.selectSystemAudioImmediately()
        XCTAssertFalse(browser.isSelected(renderer))
        XCTAssertNil(browser.selectedRendererDisplayName)
        XCTAssertNil(defaults.string(forKey: "UPnPSelectedRendererID"))
        XCTAssertEqual(selectionChangeCount, 2)
    }

    @MainActor
    func testImmediateRendererSelectionIsExclusiveAndPersistsAcrossLaunches() {
        let suiteName = "UPnPDiscoveryTests.rendererSelection"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let browser = UPnPRendererBrowser(userDefaults: defaults)
        var selectionChangeCount = 0
        browser.selectionCommitHandler = { selectionChangeCount += 1 }
        let first = makeRenderer(id: "uuid:first", host: "192.168.1.50")
        let second = makeRenderer(id: "uuid:second", host: "192.168.1.60")

        browser.selectImmediately(first)
        XCTAssertTrue(browser.isSelected(first))
        XCTAssertFalse(browser.isSelected(second))

        browser.selectImmediately(second)
        XCTAssertFalse(browser.isSelected(first))
        XCTAssertTrue(browser.isSelected(second))
        XCTAssertEqual(selectionChangeCount, 2)
        XCTAssertEqual(browser.selectedRenderer?.id, second.id)
        XCTAssertEqual(browser.selectedRendererDisplayName, second.friendlyName)
        XCTAssertEqual(
            defaults.string(forKey: "UPnPSelectedRendererID"),
            second.id
        )

        browser.selectImmediately(second)
        XCTAssertEqual(selectionChangeCount, 2)

        let restoredBrowser = UPnPRendererBrowser(userDefaults: defaults)
        XCTAssertEqual(
            restoredBrowser.selectedRendererDisplayName,
            second.friendlyName
        )

        XCTAssertTrue(restoredBrowser.isSelected(second))
        restoredBrowser.selectSystemAudioImmediately()
        XCTAssertNil(restoredBrowser.selectedRendererDisplayName)
        XCTAssertNil(defaults.string(forKey: "UPnPSelectedRendererID"))
    }

    func testSSDPResponseParserUsesCaseInsensitiveHeaders() throws {
        let data = Data(
            """
            HTTP/1.1 200 OK\r
            CACHE-CONTROL: max-age=1800\r
            LoCaTiOn: http://192.168.1.50:49152/device.xml\r
            ST: urn:schemas-upnp-org:device:MediaRenderer:2\r
            USN: uuid:renderer::urn:schemas-upnp-org:device:MediaRenderer:2\r
            SERVER: Test/1.0 UPnP/1.1 Renderer/2.0\r
            \r
            """.utf8
        )

        let response = try SSDPResponseParser.parse(data)

        XCTAssertEqual(
            response.location,
            URL(string: "http://192.168.1.50:49152/device.xml")
        )
        XCTAssertEqual(response.searchTarget, "urn:schemas-upnp-org:device:MediaRenderer:2")
        XCTAssertEqual(response.server, "Test/1.0 UPnP/1.1 Renderer/2.0")
    }

    func testSSDPAdvertisementParserAcceptsAliveNotification() throws {
        let data = Data(
            """
            NOTIFY * HTTP/1.1\r
            HOST: 239.255.255.250:1900\r
            NT: urn:schemas-upnp-org:device:MediaRenderer:1\r
            NTS: ssdp:alive\r
            LOCATION: http://192.168.1.60:49152/device.xml\r
            USN: uuid:renderer::urn:schemas-upnp-org:device:MediaRenderer:1\r
            \r
            """.utf8
        )

        let response = try SSDPAdvertisementParser.parseAlive(data)

        XCTAssertEqual(
            response.location,
            URL(string: "http://192.168.1.60:49152/device.xml")
        )
        XCTAssertEqual(response.searchTarget, "urn:schemas-upnp-org:device:MediaRenderer:1")
    }

    func testSSDPAdvertisementParserRejectsByebyeNotification() {
        let data = Data(
            """
            NOTIFY * HTTP/1.1\r
            NT: upnp:rootdevice\r
            NTS: ssdp:byebye\r
            LOCATION: http://192.168.1.60/device.xml\r
            \r
            """.utf8
        )

        XCTAssertThrowsError(try SSDPAdvertisementParser.parseAlive(data))
    }

    func testSubnetCandidatesCoverLocalSlash24ButExcludeReservedAndSelf() {
        let hosts = LocalIPv4Subnet.candidateHosts(
            address: "192.168.0.184",
            netmask: "255.255.255.0"
        )

        XCTAssertEqual(hosts.count, 253)
        XCTAssertTrue(hosts.contains("192.168.0.186"))
        XCTAssertFalse(hosts.contains("192.168.0.0"))
        XCTAssertFalse(hosts.contains("192.168.0.184"))
        XCTAssertFalse(hosts.contains("192.168.0.255"))
    }

    func testSubnetCandidatesBoundBroadPrivateNetworkToLocalSlash24() {
        let hosts = LocalIPv4Subnet.candidateHosts(
            address: "10.42.17.8",
            netmask: "255.255.0.0"
        )

        XCTAssertEqual(hosts.count, 253)
        XCTAssertTrue(hosts.contains("10.42.17.200"))
        XCTAssertFalse(hosts.contains("10.42.18.1"))
    }

    func testSubnetCandidatesRejectPublicNetwork() {
        XCTAssertTrue(
            LocalIPv4Subnet.candidateHosts(
                address: "203.0.113.5",
                netmask: "255.255.255.0"
            ).isEmpty
        )
    }

    func testDeviceDescriptionChoosesHighestAVTransportVersionAndResolvesURLs() throws {
        let data = Data(
            """
            <?xml version="1.0"?>
            <root xmlns="urn:schemas-upnp-org:device-1-0">
              <URLBase>http://192.168.1.50:49152/base/</URLBase>
              <device>
                <deviceType>urn:schemas-upnp-org:device:MediaRenderer:2</deviceType>
                <friendlyName>Living Room Renderer</friendlyName>
                <manufacturer>Example Audio</manufacturer>
                <modelName>Reference One</modelName>
                <UDN>uuid:renderer-1</UDN>
                <serviceList>
                  <service>
                    <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
                    <serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>
                    <SCPDURL>avtransport1.xml</SCPDURL>
                    <controlURL>/control/avtransport1</controlURL>
                    <eventSubURL>/events/avtransport1</eventSubURL>
                  </service>
                  <service>
                    <serviceType>urn:schemas-upnp-org:service:AVTransport:2</serviceType>
                    <serviceId>urn:upnp-org:serviceId:AVTransport2</serviceId>
                    <SCPDURL>avtransport2.xml</SCPDURL>
                    <controlURL>/control/avtransport2</controlURL>
                    <eventSubURL>/events/avtransport2</eventSubURL>
                  </service>
                  <service>
                    <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
                    <serviceId>urn:upnp-org:serviceId:RenderingControl</serviceId>
                    <SCPDURL>rendering.xml</SCPDURL>
                    <controlURL>/control/rendering</controlURL>
                    <eventSubURL>/events/rendering</eventSubURL>
                  </service>
                  <service>
                    <serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType>
                    <serviceId>urn:upnp-org:serviceId:ConnectionManager</serviceId>
                    <SCPDURL>connection.xml</SCPDURL>
                    <controlURL>/control/connection</controlURL>
                    <eventSubURL>/events/connection</eventSubURL>
                  </service>
                </serviceList>
              </device>
            </root>
            """.utf8
        )

        let renderer = try UPnPDeviceDescriptionParser.parse(
            data,
            descriptionURL: URL(string: "http://192.168.1.50:49152/device.xml")!
        )

        XCTAssertEqual(renderer.friendlyName, "Living Room Renderer")
        XCTAssertEqual(renderer.uniqueDeviceName, "uuid:renderer-1")
        XCTAssertEqual(renderer.avTransport.version, 2)
        XCTAssertEqual(
            renderer.avTransport.controlURL,
            URL(string: "http://192.168.1.50:49152/control/avtransport2")
        )
        XCTAssertEqual(
            renderer.avTransport.serviceDescriptionURL,
            URL(string: "http://192.168.1.50:49152/base/avtransport2.xml")
        )
        XCTAssertNotNil(renderer.renderingControl)
        XCTAssertNotNil(renderer.connectionManager)
    }

    func testServiceDescriptionFindsOptionalTransportCapabilities() throws {
        let data = Data(
            """
            <?xml version="1.0"?>
            <scpd xmlns="urn:schemas-upnp-org:service-1-0">
              <actionList>
                <action><name>SetAVTransportURI</name></action>
                <action><name>SetNextAVTransportURI</name></action>
                <action><name>Play</name></action>
                <action><name>Pause</name></action>
                <action><name>Seek</name></action>
              </actionList>
            </scpd>
            """.utf8
        )

        let actions = try UPnPServiceDescriptionParser.actionNames(from: data)
        let capabilities = UPnPRendererCapabilities(avTransportActions: actions)

        XCTAssertTrue(capabilities.supportsPlay)
        XCTAssertTrue(capabilities.supportsPause)
        XCTAssertTrue(capabilities.supportsSeek)
        XCTAssertTrue(capabilities.supportsSetNext)
        XCTAssertFalse(capabilities.supportsStop)
    }

    func testDeviceWithoutAVTransportIsRejected() {
        let data = Data(
            """
            <root xmlns="urn:schemas-upnp-org:device-1-0">
              <device>
                <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
                <friendlyName>Incomplete Renderer</friendlyName>
              </device>
            </root>
            """.utf8
        )

        XCTAssertThrowsError(
            try UPnPDeviceDescriptionParser.parse(
                data,
                descriptionURL: URL(string: "http://192.168.1.60/device.xml")!
            )
        ) { error in
            XCTAssertEqual(error as? UPnPDiscoveryError, .missingAVTransport)
        }
    }

    private func makeRenderer(
        id: String,
        host: String
    ) -> UPnPRendererDescriptor {
        let baseURL = URL(string: "http://\(host)")!
        let avTransport = UPnPServiceDescriptor(
            serviceType: "urn:schemas-upnp-org:service:AVTransport:1",
            serviceID: nil,
            controlURL: baseURL.appending(path: "control"),
            eventSubscriptionURL: nil,
            serviceDescriptionURL: nil
        )
        return UPnPRendererDescriptor(
            friendlyName: id,
            uniqueDeviceName: id,
            manufacturer: nil,
            modelName: nil,
            descriptionURL: baseURL.appending(path: "device.xml"),
            avTransport: avTransport,
            renderingControl: nil,
            connectionManager: nil,
            capabilities: .unknown
        )
    }
}

private actor EndpointRefreshTransport: UPnPHTTPTransport {
    private var receivedPorts: [Int] = []

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        receivedPorts.append(request.url?.port ?? 0)
        let xml = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
          <s:Body><Response><CurrentTransportState>STOPPED</CurrentTransportState>
          <Track>1</Track><RelTime>0:00:00</RelTime></Response></s:Body>
        </s:Envelope>
        """
        return (
            Data(xml.utf8),
            HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        )
    }

    func ports() -> [Int] { receivedPorts }
}

@MainActor
private final class UnusedRendererConnection: NavidromeCatalogConnectionProviding {
    func catalogCredentials() throws -> NavidromeCatalogCredentials {
        throw UPnPPlaybackError.missingNavidromeConnection
    }
}
