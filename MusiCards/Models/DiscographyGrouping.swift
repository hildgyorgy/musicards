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

    let preferredOrder = [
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
    let secondary = Set((group.secondaryTypes ?? []).map(normalizedType).filter { !$0.isEmpty })
    let isLive = primary == "live" || secondary.contains("live")
    let featuredType = secondaryTypeOrder.first { secondary.contains($0.key) }
    if let featuredType {
        return isLive ? "\(featuredType.title) + Live" : featuredType.title
    }
    guard secondary.subtracting(["live"]).isEmpty else { return "Other" }

    let primaryTitles = ["album": "Album", "ep": "EP", "single": "Single", "broadcast": "Broadcast"]
    let base = primaryTitles[primary] ?? secondaryTypeOrder.first { $0.key == primary }?.title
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

private func normalizedType(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .replacingOccurrences(of: "-", with: " ")
}
