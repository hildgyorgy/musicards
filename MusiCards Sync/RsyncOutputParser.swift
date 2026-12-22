import Foundation

nonisolated enum RsyncChangeKind: Sendable {
    case newFile, modifiedFile, newFolder, deletedFile, deletedFolder
    case systemCleanup, newLink, modifiedLink, typeChange

    var paths: WritableKeyPath<SyncPreview, [String]> {
        switch self {
        case .newFile: \.newFiles
        case .modifiedFile: \.modifiedFiles
        case .newFolder: \.newFolders
        case .deletedFile: \.deletedFiles
        case .deletedFolder: \.deletedFolders
        case .systemCleanup: \.systemCleanup
        case .newLink: \.newLinks
        case .modifiedLink: \.modifiedLinks
        case .typeChange: \.typeChanges
        }
    }

    static let overwrites: [Self] = [.modifiedFile, .modifiedLink, .typeChange]
    static let deletions: [Self] = [.deletedFile, .deletedFolder, .systemCleanup]
}

nonisolated struct RsyncPreviewParser: Sendable {
    func parse(_ output: String, replacingTypesAt replacements: Set<String> = []) -> SyncPreview {
        var preview = SyncPreview()
        for line in output.split(separator: "\n") {
            guard let change = change(in: line, replacingTypesAt: replacements) else { continue }
            preview[keyPath: change.kind.paths].append(change.path)
            if change.kind == .typeChange {
                preview.replacementTypeCodes[change.path] = change.typeCode
            }
        }
        return preview
    }

    func change(in line: Substring, replacingTypesAt replacements: Set<String>)
        -> (kind: RsyncChangeKind, path: String, typeCode: Character?)?
    {
        guard let separator = line.firstIndex(of: "|") else { return nil }
        let item = line[..<separator]
        let path = String(line[line.index(after: separator)...])
        guard !path.isEmpty else { return nil }

        if item.trimmingCharacters(in: .whitespaces) == "*deleting" {
            let basename = URL(fileURLWithPath: path).lastPathComponent
            let systemNames = [".DS_Store", ".Spotlight-V100", ".Trashes"]
            if systemNames.contains(basename) || basename.hasPrefix("._") {
                return (.systemCleanup, path, nil)
            }
            return (path.hasSuffix("/") ? .deletedFolder : .deletedFile, path, nil)
        }

        let kind: RsyncChangeKind
        switch item {
        case "<f+++++++++", ">f+++++++++", "cS+++++++++", "cD+++++++++": kind = .newFile
        case "cd+++++++++": kind = .newFolder
        case "cL+++++++++": kind = .newLink
        case _ where item.hasPrefix(">f") || item.hasPrefix("<f") || item.hasPrefix(".f"):
            kind = .modifiedFile
        case _ where item.hasPrefix("cS") || item.hasPrefix(".S") || item.hasPrefix("cD") || item.hasPrefix(".D"):
            kind = .modifiedFile
        case _ where item.hasPrefix("cL") || item.hasPrefix(".L"):
            kind = .modifiedLink
        default:
            return nil
        }

        let typeCode = item.dropFirst().first
        switch kind {
        case .newFile, .newFolder, .newLink:
            if replacements.contains(Self.withoutDirectorySuffix(path)) {
                return (.typeChange, path, typeCode)
            }
        default:
            break
        }
        return (kind, path, typeCode)
    }

    static func withoutDirectorySuffix(_ path: String) -> String {
        path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    func typeReplacementPaths(in output: String) -> Set<String> {
        let suffix = " exists (type change)"
        return Set(output.split(separator: "\n").compactMap { line in
            guard line.hasSuffix(suffix) else { return nil }
            return String(line.dropLast(suffix.count))
        })
    }
}

nonisolated struct RsyncCompletedItemRecord: Equatable, Sendable {
    let path: String
    let displayLine: String
}

nonisolated struct RsyncCompletedItemParser: Sendable {
    func parse(_ line: String) -> RsyncCompletedItemRecord? {
        guard let firstSeparator = line.firstIndex(of: "|"),
              let lastSeparator = line.lastIndex(of: "|"),
              firstSeparator != lastSeparator else {
            return nil
        }

        let byteCountStart = line.index(after: lastSeparator)
        let byteCount = line[byteCountStart...]
        guard !byteCount.isEmpty,
              byteCount.allSatisfy(\.isNumber) else {
            return nil
        }

        let pathStart = line.index(after: firstSeparator)
        let path = String(line[pathStart..<lastSeparator])
        guard !path.isEmpty else { return nil }

        return RsyncCompletedItemRecord(
            path: path,
            displayLine: String(line[..<lastSeparator])
        )
    }
}

nonisolated struct RsyncProgressTracker: Sendable {
    let plannedSummary: SyncSummary
    private let expectedReplacements: Set<String>
    private var completed: [RsyncChangeKind: Set<Data>] = [:]

    init(preview: SyncPreview = SyncPreview()) {
        plannedSummary = SyncSummary(preview: preview)
        expectedReplacements = Set(preview.typeChanges.map(RsyncPreviewParser.withoutDirectorySuffix))
    }

    var totalCount: Int { plannedSummary.affectedFileCount }
    var completedCount: Int { completedSummary.affectedFileCount }

    var progress: Double? {
        guard totalCount > 0 else { return nil }
        return min(1, Double(completedCount) / Double(totalCount))
    }

    mutating func recordCompletion(_ record: RsyncCompletedItemRecord) -> Bool {
        guard let change = RsyncPreviewParser().change(
            in: record.displayLine[...], replacingTypesAt: expectedReplacements
        ) else { return false }
        return completed[change.kind, default: []].insert(Data(change.path.utf8)).inserted
    }

    var completedSummary: SyncSummary {
        SyncSummary(
            newFiles: completed[.newFile]?.count ?? 0,
            modifiedFiles: completed[.modifiedFile]?.count ?? 0,
            newFolders: completed[.newFolder]?.count ?? 0,
            deletedFiles: completed[.deletedFile]?.count ?? 0,
            deletedFolders: completed[.deletedFolder]?.count ?? 0,
            systemCleanup: completed[.systemCleanup]?.count ?? 0,
            newLinks: completed[.newLink]?.count ?? 0,
            modifiedLinks: completed[.modifiedLink]?.count ?? 0,
            typeChanges: completed[.typeChange]?.count ?? 0
        )
    }
}
