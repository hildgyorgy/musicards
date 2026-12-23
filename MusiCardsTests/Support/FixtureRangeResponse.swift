#if DEBUG && (os(macOS) || os(iOS))
import Foundation
@testable import MusiCards

nonisolated func fixtureRangeResponse(
    data: Data,
    start: Int64,
    end: Int64
) -> HTTPRangeLoadResult {
    let range = Int(start)..<(Int(end) + 1)
    return HTTPRangeLoadResult(
        statusCode: 206,
        contentRange: "bytes \(start)-\(end)/\(data.count)",
        data: data.subdata(in: range),
        exceededLimit: false
    )
}
#endif
