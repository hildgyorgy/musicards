//
//  DiscographyGrouping.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 08..
//

import Foundation

struct DiscographySection: Identifiable {
    let title: String
    let items: [MBReleaseGroupSummary]

    var id: String { title }
}

func groupedDiscographySections(from releaseGroups: [MBReleaseGroupSummary]) -> [DiscographySection] {
    let filtered = releaseGroups.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    let grouped = Dictionary(grouping: filtered) { group in
        releaseGroupCategory(group)
    }

    return preferredOrder.compactMap { title in
        guard let items = grouped[title], !items.isEmpty else { return nil }

        let sorted = items.sorted {
            ($0.firstReleaseDate ?? "") > ($1.firstReleaseDate ?? "")
        }

        return DiscographySection(title: title, items: sorted)
    }
}

private func releaseGroupCategory(_ group: MBReleaseGroupSummary) -> String {
    let primary = normalizedType(group.primaryType ?? "")
    var isLive = primary == "live"
    var hasSecondaryType = false
    var bestTypeIndex: Int?

    for rawType in group.secondaryTypes ?? [] {
        let type = normalizedType(rawType)
        switch type {
        case "": continue
        case "live": isLive = true
        default:
            hasSecondaryType = true
            if let index = secondaryTypeIndices[type], index < (bestTypeIndex ?? secondaryTypeOrder.count) {
                bestTypeIndex = index
            }
        }
    }

    if let bestTypeIndex {
        let title = secondaryTypeOrder[bestTypeIndex].title
        return isLive ? "\(title) + Live" : title
    }
    guard !hasSecondaryType else { return "Other" }

    let base = primaryTitles[primary] ?? secondaryTypeIndices[primary].map { secondaryTypeOrder[$0].title }
    if let base {
        return isLive ? "\(base) + Live" : base
    }
    return isLive && (primary.isEmpty || primary == "live" || primary == "other") ? "Live" : "Other"
}

// Prefer the specific type when MusicBrainz lists several secondary types.
private let secondaryTypeOrder: [(key: String, title: String)] = [
    ("soundtrack", "Soundtrack"), ("dj mix", "DJ Mix"), ("mixtape/street", "Mixtape"),
    ("mixtape", "Mixtape"), ("remix", "Remix"), ("demo", "Demo"),
    ("compilation", "Compilation")
]

private let preferredOrder = [
    "Album", "Album + Live",
    "EP", "EP + Live",
    "Single", "Single + Live",
    "Compilation", "Compilation + Live",
    "Soundtrack", "Soundtrack + Live",
    "Live", "Remix", "Remix + Live",
    "DJ Mix", "DJ Mix + Live",
    "Mixtape", "Mixtape + Live",
    "Demo", "Demo + Live",
    "Broadcast", "Broadcast + Live",
    "Other"
]

private let primaryTitles = ["album": "Album", "ep": "EP", "single": "Single", "broadcast": "Broadcast"]
private let secondaryTypeIndices = Dictionary(uniqueKeysWithValues:
    secondaryTypeOrder.enumerated().map { ($0.element.key, $0.offset) }
)

private func normalizedType(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .replacingOccurrences(of: "-", with: " ")
}
