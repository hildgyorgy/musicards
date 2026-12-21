import Foundation

nonisolated enum UPnPSOAPRequest {
    static func make(
        service: UPnPServiceDescriptor, action: String, arguments: [(String, String)]
    ) -> URLRequest {
        var request = URLRequest(url: service.controlURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue(
            "text/xml; charset=\"utf-8\"",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue(
            "\"\(service.serviceType)#\(action)\"",
            forHTTPHeaderField: "SOAPAction"
        )
        request.httpBody = Self.envelope(
            serviceType: service.serviceType,
            action: action,
            arguments: arguments
        )
        return request
    }

    private static func envelope(
        serviceType: String,
        action: String,
        arguments: [(String, String)]
    ) -> Data {
        let argumentXML = arguments.map { name, value in
            "<\(name)>\(xmlEscaped(value))</\(name)>"
        }.joined()
        return Data(
            """
            <?xml version="1.0" encoding="utf-8"?>
            <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
              <s:Body>
                <u:\(action) xmlns:u="\(xmlEscaped(serviceType))">\(argumentXML)</u:\(action)>
              </s:Body>
            </s:Envelope>
            """.utf8
        )
    }

    private static func xmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
