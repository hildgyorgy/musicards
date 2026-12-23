import Foundation

nonisolated struct ConnectionManagerClient: Sendable {
    let service: UPnPServiceDescriptor
    var transport: any UPnPHTTPTransport = URLSessionUPnPHTTPTransport()

    func sinkProtocolInfo() async throws -> String {
        let request = UPnPSOAPRequest.make(
            service: service, action: "GetProtocolInfo", arguments: []
        )
        let (data, response) = try await transport.data(for: request)
        guard (200..<300).contains(response.statusCode),
              let sink = try UPnPSOAPResponseParser.parse(data)["Sink"] else {
            throw UPnPDiscoveryError.invalidHTTPResponse
        }
        return sink
    }
}
