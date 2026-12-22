//
//  ClassicalTrackFormatter.swift
//  MusiCards
//
//  Ported from MBViewer.
//

import Foundation

private struct ClassicalTitleSplit {
    let workLine: String
    let movLine: String
}

private struct ColonSplit {
    let left: String
    let right: String
}

private struct PreparedTrackTitle {
    let track: MBTrack
    let rawTitle: String
    let baseWork: String
    let baseMov: String
    let hasColon: Bool
    let colonWork: String
    let colonMov: String
}

enum TrackDisplayRow: Hashable {
    case composerHeader(String?)
    case workHeader(String)
    case standaloneSeparator
    case track(
        releaseTrackID: String?,
        position: Int?,
        title: String,
        length: String?,
        recordingID: String?,
        isMovement: Bool
    )
}

enum ClassicalTrackFormatter {
    private struct WorkGroup: Equatable {
        let title: String
        let composer: String?
    }

    static func buildRows(
        from tracks: [MBTrack],
        composerForTrack: ((MBTrack) -> String?)? = nil
    ) -> [TrackDisplayRow] {
        let prepared = prepareTracks(tracks)
        let runLengths = computeRunLengths(prepared)

        var rows: [TrackDisplayRow] = []
        var previousGroup: WorkGroup?

        for (index, item) in prepared.enumerated() {
            let hasBaseSplit = !item.baseWork.isEmpty && !item.baseMov.isEmpty
            let runLength = runLengths[index]

            var usedColonGate = false
            var workLine = item.baseWork
            var movLine = item.baseMov

            if !hasBaseSplit,
               item.hasColon,
               !item.colonWork.isEmpty,
               !item.colonMov.isEmpty,
               runLength >= 2 {
                usedColonGate = true
                workLine = item.colonWork
                movLine = item.colonMov
            }

            let work = workLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let mov = movLine.trimmingCharacters(in: .whitespacesAndNewlines)

            let isMovement = (hasBaseSplit || usedColonGate) && !work.isEmpty && !mov.isEmpty
            if isMovement {
                let group = WorkGroup(title: work, composer: cleaned(composerForTrack?(item.track)))
                if group != previousGroup {
                    if previousGroup == nil || group.composer != previousGroup?.composer {
                        rows.append(.composerHeader(group.composer))
                    }
                    rows.append(.workHeader(group.title))
                }
                previousGroup = group
            } else if previousGroup != nil {
                rows.append(.standaloneSeparator)
                previousGroup = nil
            }

            rows.append(
                .track(
                    releaseTrackID: item.track.id,
                    position: item.track.position,
                    title: isMovement ? mov : item.rawTitle,
                    length: formatTrackLength(item.track.length),
                    recordingID: item.track.recording?.id,
                    isMovement: isMovement
                )
            )
        }

        return rows
    }

    private static func splitClassicalTitle(_ raw: String) -> ClassicalTitleSplit {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else {
            return ClassicalTitleSplit(workLine: "", movLine: "")
        }

        let t = normalizeWhitespace(s)

        if let colonIndex = t.firstIndex(of: ":") {
            let left = String(t[..<colonIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(t[t.index(after: colonIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)

            let romanPattern = #"^([IVXLCDM]{1,7})\s*[.:]\s+"#
            if right.range(of: romanPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return ClassicalTitleSplit(workLine: left, movLine: right)
            }
        }

        return ClassicalTitleSplit(workLine: t, movLine: "")
    }

    private static func splitFirstColon(_ raw: String) -> ColonSplit? {
        let s = String(raw)
        guard let colonIndex = s.firstIndex(of: ":") else { return nil }

        let left = String(s[..<colonIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(s[s.index(after: colonIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)

        // A live-performance label is not a work title.
        guard left.caseInsensitiveCompare("Live") != .orderedSame else { return nil }
        return ColonSplit(left: left, right: right)
    }

    private static func prepareTracks(_ tracks: [MBTrack]) -> [PreparedTrackTitle] {
        tracks.map { track in
            let rawTitle = String(track.title).trimmingCharacters(in: .whitespacesAndNewlines)

            let colon = splitFirstColon(rawTitle)
            let base = colon == nil ? nil : splitClassicalTitle(rawTitle)

            return PreparedTrackTitle(
                track: track,
                rawTitle: rawTitle,
                baseWork: base?.workLine.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                baseMov: base?.movLine.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                hasColon: colon != nil,
                colonWork: colon?.left.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                colonMov: colon?.right.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            )
        }
    }

    private static func computeRunLengths(_ prepared: [PreparedTrackTitle]) -> [Int] {
        var runLengths = Array(repeating: 0, count: prepared.count)
        var i = 0

        while i < prepared.count {
            let current = prepared[i]

            if !current.hasColon || current.colonWork.isEmpty {
                runLengths[i] = 0
                i += 1
                continue
            }

            let work = current.colonWork
            var j = i + 1

            while j < prepared.count,
                  prepared[j].hasColon,
                  !prepared[j].colonWork.isEmpty,
                  prepared[j].colonWork == work {
                j += 1
            }

            let runLength = j - i
            for k in i..<j {
                runLengths[k] = runLength
            }

            i = j
        }

        return runLengths
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"\s+"#,
            with: " ",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleaned(_ text: String?) -> String? {
        guard let name = text?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        return name
    }

    private static func formatTrackLength(_ milliseconds: Int?) -> String? {
        guard let milliseconds, milliseconds > 0 else { return nil }


        return MBTextFormatter.minutesAndSeconds(milliseconds / 1000)
    }
}
