import Foundation
import OSLog

nonisolated protocol UPnPHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

nonisolated final class URLSessionUPnPHTTPTransport:
    UPnPHTTPTransport, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw UPnPDiscoveryError.unsafeEndpoint }
        try UPnPEndpointPolicy.validate(url)
        let (data, response) = try await session.data(for: request, delegate: UPnPRedirectPolicy())
        guard let response = response as? HTTPURLResponse else {
            throw UPnPDiscoveryError.invalidHTTPResponse
        }
        return (data, response)
    }
}

nonisolated enum UPnPTransportState: Equatable, Sendable {
    case playing
    case pausedPlayback
    case stopped
    case transitioning
    case noMediaPresent
    case unknown(String)

    init(_ rawValue: String) {
        switch rawValue.uppercased() {
        case "PLAYING": self = .playing
        case "PAUSED_PLAYBACK": self = .pausedPlayback
        case "STOPPED": self = .stopped
        case "TRANSITIONING": self = .transitioning
        case "NO_MEDIA_PRESENT": self = .noMediaPresent
        default: self = .unknown(rawValue)
        }
    }

    var isActive: Bool {
        switch self {
        case .playing, .pausedPlayback, .transitioning: true
        default: false
        }
    }
}

nonisolated struct AVTransportStatus: Equatable, Sendable {
    let state: UPnPTransportState
    let status: String?
    let speed: String?
}

nonisolated struct AVTransportPosition: Equatable, Sendable {
    let trackNumber: Int?
    let duration: TimeInterval?
    let relativeTime: TimeInterval?
    let trackURI: URL?
}

nonisolated struct AVTransportMediaInfo: Equatable, Sendable {
    let numberOfTracks: Int?
    let currentURI: URL?
    let nextURI: URL?
}

nonisolated struct AVTransportSnapshot: Equatable, Sendable {
    let transport: AVTransportStatus
    let position: AVTransportPosition
    var mediaInfo: AVTransportMediaInfo? = nil
}

nonisolated protocol AVTransportControlling: Sendable {
    func snapshot() async throws -> AVTransportSnapshot
    func positionInfo() async throws -> AVTransportPosition
    func setTransportURI(_ uri: URL, metadata: String) async throws
    func setNextTransportURI(_ uri: URL?, metadata: String) async throws
    func play() async throws
    func pause() async throws
    func stop() async throws
    func seek(to position: TimeInterval) async throws
    func mediaInfo() async throws -> AVTransportMediaInfo
    func setNormalPlayMode() async throws
}

extension AVTransportControlling {
    nonisolated func mediaInfo() async throws -> AVTransportMediaInfo { throw RendererPlaylistError.unavailable }
    nonisolated func setNormalPlayMode() async throws { throw RendererPlaylistError.unavailable }
}

nonisolated enum AVTransportClientError: LocalizedError, Equatable, Sendable {
    case invalidSeekPosition
    case invalidResponse
    case httpStatus(Int)
    case soapFault(code: String?, description: String?)

    var errorDescription: String? {
        switch self {
        case .invalidSeekPosition:
            "The renderer seek position is invalid."
        case .invalidResponse:
            "The renderer returned an invalid AVTransport response."
        case let .httpStatus(status):
            "The renderer returned HTTP status \(status)."
        case let .soapFault(code, description):
            description?.nilIfEmpty
                ?? code.map { "The renderer returned UPnP error \($0)." }
                ?? "The renderer rejected the AVTransport request."
        }
    }
}

nonisolated struct AVTransportClient: Sendable {
    private static let logger = Logger(
        subsystem: "hu.hildgyorgy.musicards",
        category: "AVTransport"
    )
    private let service: UPnPServiceDescriptor
    private let transport: any UPnPHTTPTransport

    init(
        service: UPnPServiceDescriptor,
        transport: any UPnPHTTPTransport = URLSessionUPnPHTTPTransport()
    ) {
        self.service = service
        self.transport = transport
    }

    func snapshot() async throws -> AVTransportSnapshot {
        let transportStatus = try await transportStatus()
        let position = try await positionInfo()
        return AVTransportSnapshot(
            transport: transportStatus,
            position: position
        )
    }

    func transportStatus() async throws -> AVTransportStatus {
        let values = try await call(action: "GetTransportInfo")
        guard let state = values["CurrentTransportState"]?.nilIfEmpty else {
            throw AVTransportClientError.invalidResponse
        }
        return AVTransportStatus(
            state: UPnPTransportState(state),
            status: values["CurrentTransportStatus"]?.nilIfEmpty,
            speed: values["CurrentSpeed"]?.nilIfEmpty
        )
    }

    func positionInfo() async throws -> AVTransportPosition {
        let values = try await call(action: "GetPositionInfo")
        return AVTransportPosition(
            trackNumber: values["Track"].flatMap(Int.init),
            duration: Self.timeInterval(values["TrackDuration"]),
            relativeTime: Self.timeInterval(values["RelTime"]),
            trackURI: values["TrackURI"]?.nilIfEmpty.flatMap(URL.init(string:))
        )
    }

    func mediaInfo() async throws -> AVTransportMediaInfo {
        let values = try await call(action: "GetMediaInfo")
        return AVTransportMediaInfo(
            numberOfTracks: values["NrTracks"].flatMap(Int.init),
            currentURI: values["CurrentURI"]?.nilIfEmpty.flatMap(URL.init(string:)),
            nextURI: values["NextURI"]?.nilIfEmpty.flatMap(URL.init(string:))
        )
    }

    func setNormalPlayMode() async throws {
        _ = try await call(action: "SetPlayMode", arguments: [("NewPlayMode", "NORMAL")])
        let values = try await call(action: "GetTransportSettings")
        guard values["PlayMode"]?.uppercased() == "NORMAL" else { throw RendererPlaylistError.notConfirmed }
    }

    func setTransportURI(_ uri: URL, metadata: String) async throws {
        _ = try await call(
            action: "SetAVTransportURI",
            arguments: [
                ("CurrentURI", uri.absoluteString),
                ("CurrentURIMetaData", metadata)
            ]
        )
    }

    func setNextTransportURI(_ uri: URL?, metadata: String) async throws {
        _ = try await call(
            action: "SetNextAVTransportURI",
            arguments: [
                ("NextURI", uri?.absoluteString ?? ""),
                ("NextURIMetaData", uri == nil ? "" : metadata)
            ]
        )
    }

    func play() async throws {
        _ = try await call(action: "Play", arguments: [("Speed", "1")])
    }

    func pause() async throws {
        _ = try await call(action: "Pause")
    }

    func stop() async throws {
        _ = try await call(action: "Stop")
    }

    func seek(to position: TimeInterval) async throws {
        guard position >= 0, let seconds = Int(exactly: position.rounded()) else {
            throw AVTransportClientError.invalidSeekPosition
        }
        _ = try await call(
            action: "Seek",
            arguments: [
                ("Unit", "REL_TIME"),
                ("Target", Self.timeString(seconds))
            ]
        )
    }

    private func call(
        action: String,
        arguments: [(String, String)] = []
    ) async throws -> [String: String] {
        let request = UPnPSOAPRequest.make(
            service: service, action: action, arguments: [("InstanceID", "0")] + arguments
        )

        let result: (Data, HTTPURLResponse)
        do {
            result = try await transport.data(for: request)
        } catch {
            let nsError = error as NSError
            Self.logger.error(
                "AVTransport request failed action=\(action, privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
            )
            throw error
        }
        let (data, response) = result
        if action != "GetTransportInfo" && action != "GetPositionInfo"
            || !(200..<300 ~= response.statusCode) {
            // Never log SOAP bodies or authenticated media URLs.
            Self.logger.notice(
                "AVTransport response action=\(action, privacy: .public) status=\(response.statusCode, privacy: .public)"
            )
        }
        let isSuccess = 200..<300 ~= response.statusCode
        let parsed = Result { try UPnPSOAPResponseParser.parseResponse(data) }
        if case let .success(soap) = parsed,
           soap.hasFault || (!isSuccess && (soap.values["errorCode"] != nil || soap.values["errorDescription"] != nil)) {
            throw AVTransportClientError.soapFault(
                code: soap.values["errorCode"],
                description: soap.values["errorDescription"] ?? soap.values["faultstring"]
            )
        }
        guard isSuccess else {
            throw AVTransportClientError.httpStatus(response.statusCode)
        }
        return try parsed.get().values
    }

    private static func timeInterval(_ value: String?) -> TimeInterval? {
        guard let value = value?.nilIfEmpty else { return nil }
        let parts = value.split(separator: ":").compactMap(Double.init)
        guard parts.count == 3 else { return nil }
        return parts[0] * 3_600 + parts[1] * 60 + parts[2]
    }

    private static func timeString(_ seconds: Int) -> String {
        "\(seconds / 3_600):" + String(
            format: "%02d:%02d",
            (seconds % 3_600) / 60,
            seconds % 60
        )
    }
}

extension AVTransportClient: AVTransportControlling {}

nonisolated enum UPnPSOAPResponseParser {
    static func parse(_ data: Data) throws -> [String: String] {
        try parseResponse(data).values
    }

    static func parseResponse(_ data: Data) throws -> (values: [String: String], hasFault: Bool) {
        let delegate = SOAPLeafValueXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), delegate.parseError == nil else {
            throw AVTransportClientError.invalidResponse
        }
        return (delegate.values, delegate.hasFault)
    }
}

private nonisolated final class SOAPLeafValueXMLDelegate:
    NSObject, XMLParserDelegate {
    var values: [String: String] = [:]
    var parseError: Error?
    private(set) var hasFault = false

    private var currentElement = ""
    private var text = ""
    private var elementPath: [String] = []

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = soapLocalName(elementName)
        elementPath.append(currentElement)
        if elementPath == ["Envelope", "Body", "Fault"] {
            hasFault = true
        }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = soapLocalName(elementName)
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == currentElement, !value.isEmpty {
            values[name] = value
        }
        currentElement = ""
        text = ""
        elementPath.removeLast()
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        self.parseError = parseError
    }
}

private nonisolated func soapLocalName(_ name: String) -> String {
    name.split(separator: ":").last.map(String.init) ?? name
}

private nonisolated extension String {
    var nilIfEmpty: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
