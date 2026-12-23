//
//  MBTextFormatter.swift.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 16..
//

import Foundation

nonisolated enum MBTextFormatter {
    static func playbackTime(_ time: TimeInterval) -> String {
        let seconds = Int(exactly: max(time.rounded(.down), 0)) ?? 0
        return minutesAndSeconds(seconds)
    }

    static func minutesAndSeconds(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func year(from text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        return String(text.prefix(4))
    }

    static func lifeSpanText(from lifeSpan: MBLifeSpan?) -> String? {
        let begin = year(from: lifeSpan?.begin)
        let end = year(from: lifeSpan?.end)

        guard !begin.isEmpty || !end.isEmpty else { return nil }
        return "\(begin)–\(end)"
    }

    static func lifeSpanTextOrEmpty(from lifeSpan: MBLifeSpan?) -> String {
        lifeSpanText(from: lifeSpan) ?? ""
    }
    
    private static let fullDateParser = makeDateFormatter("yyyy-MM-dd")
    private static let monthDateParser = makeDateFormatter("yyyy-MM")
    private static let fullDateDisplay = makeDateFormatter(nil)
    private static let monthDateDisplay = makeDateFormatter("MMMM yyyy")

    private static func makeDateFormatter(_ format: String?) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        if let format {
            formatter.dateFormat = format
        } else {
            formatter.dateStyle = .medium
            formatter.dateFormat = nil
        }
        return formatter
    }

    static func displayDate(from text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        if let date = fullDateParser.date(from: text) {
            return fullDateDisplay.string(from: date)
        }
        if let date = monthDateParser.date(from: text) {
            return monthDateDisplay.string(from: date)
        }
        return text
    }

    static func releaseMetaLine(
        year: String?,
        country: String?,
        label: String?,
        format: String?
    ) -> String {
        [
            year,
            country,
            label,
            format
        ]
        .compactMap { value in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
        .joined(separator: " • ")
    }
    
    static func artistLine(from artistCredit: [MBArtistCredit]?) -> String {
        guard let artistCredit else { return "" }

        var line = ""
        for (index, credit) in artistCredit.enumerated() {
            line += credit.name
            if index < artistCredit.count - 1 {
                line += artistCreditSeparator(after: credit)
            }
        }
        return line
    }

    static func artistCreditSeparator(after credit: MBArtistCredit) -> String {
        credit.joinPhrase ?? ", "
    }
}

nonisolated enum MusicBrainzAnnotationFormatter {
    private static let inlineMarkup = try! NSRegularExpression(
        pattern: #"\[(https?://[^\s|\[\]]+)(?:\|([^\]\n]+))?\]|(?<!')('{5}|'{3}|'{2})(?!')(.+?)\3(?!')"#,
        options: [.caseInsensitive]
    )
    private static let heading = try! NSRegularExpression(pattern: #"^(={1,3})[ \t]+(.+?)[ \t]+\1$"#)
    private static let links = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func format(_ annotation: String?) -> AttributedString? {
        guard let annotation, !annotation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let lines = annotation.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .newlines)
            .components(separatedBy: "\n")
        var result = AttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 { result.append(AttributedString("\n")) }
            result.append(formatLine(line))
        }
        return result
    }

    private static func formatLine(_ line: String) -> AttributedString {
        if line.hasPrefix("        ") {
            var code = AttributedString(unescape(String(line.dropFirst(8))))
            code.inlinePresentationIntent = .code
            return code
        }
        if line.hasPrefix("    * ") {
            return AttributedString("• ") + formatInline(String(line.dropFirst(6)))
        }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed == "----" { return AttributedString("────────") }
        if let match = heading.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let range = Range(match.range(at: 2), in: trimmed) {
            var title = formatInline(String(trimmed[range]))
            title.inlinePresentationIntent = .stronglyEmphasized
            return title
        }
        return formatInline(line)
    }

    private static func formatInline(_ text: String) -> AttributedString {
        var result = AttributedString()
        var cursor = text.startIndex
        for match in inlineMarkup.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            result.append(plainText(String(text[cursor..<range.lowerBound])))
            if let address = Range(match.range(at: 1), in: text) {
                let label = Range(match.range(at: 2), in: text) ?? address
                var link = AttributedString(unescape(String(text[label])))
                link.link = webURL(String(text[address]))
                result.append(link)
            } else if let marker = Range(match.range(at: 3), in: text),
                      let content = Range(match.range(at: 4), in: text) {
                var styled = formatInline(String(text[content]))
                switch text[marker].count {
                case 2: styled.inlinePresentationIntent = .emphasized
                case 3: styled.inlinePresentationIntent = .stronglyEmphasized
                default: styled.inlinePresentationIntent = [.stronglyEmphasized, .emphasized]
                }
                result.append(styled)
            }
            cursor = range.upperBound
        }
        result.append(plainText(String(text[cursor...])))
        return result
    }

    private static func plainText(_ text: String) -> AttributedString {
        let text = unescape(text)
        var result = AttributedString()
        var cursor = text.startIndex
        for match in links.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let url = webURL(String(text[range])) else { continue }
            result.append(AttributedString(String(text[cursor..<range.lowerBound])))
            var link = AttributedString(String(text[range]))
            link.link = url
            result.append(link)
            cursor = range.upperBound
        }
        result.append(AttributedString(String(text[cursor...])))
        return result
    }

    private static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false else { return nil }
        return url
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&#91;", with: "[")
            .replacingOccurrences(of: "&#93;", with: "]")
    }
}
