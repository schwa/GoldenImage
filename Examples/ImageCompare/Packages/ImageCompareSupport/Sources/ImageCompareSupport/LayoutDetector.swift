import Foundation
import UniformTypeIdentifiers

/// One way to read dropped files as a table: a set of columns and a guessed reference column.
public struct Interpretation: Identifiable, Hashable, Sendable {
    public var id: String { title }
    public var title: String
    public var columns: [BatchColumn]
    public var referenceIndex: Int

    public init(title: String, columns: [BatchColumn]) {
        self.title = title
        self.columns = columns
        referenceIndex = LayoutDetector.guessReferenceIndex(columns.map(\.name))
    }
}

public enum Detection: Sendable {
    /// One or two images. The first is the guessed reference.
    case pair(URL, URL?)
    /// Best interpretation first.
    case table([Interpretation])
}

public enum LayoutDetectorError: Error, LocalizedError {
    case noImages

    public var errorDescription: String? {
        "No images found."
    }
}

public enum LayoutDetector {
    static let referenceWords: Set<String> = [
        "ref", "reference", "gt", "groundtruth", "truth", "original", "orig", "native",
        "source", "src", "golden", "gold", "expected", "baseline", "target", "master",
    ]
    static let separators: Set<Character> = ["_", "-", ".", " ", "@"]
    /// Column name for files that have no variant token, such as `kitchen.png` next to `kitchen_fast.png`.
    static let untaggedName = "original"

    public static func detect(_ urls: [URL]) throws -> Detection {
        var folders: [URL] = []
        var images: [URL] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                folders.append(url)
            } else if isImage(url) {
                images.append(url)
            }
        }
        if folders.count >= 2 {
            return try table([folderInterpretation(folders, title: "Dropped folders")].compactMap(\.self))
        }
        if let folder = folders.first {
            return try detect(folder: folder)
        }
        return try detect(images: images)
    }

    static func detect(folder: URL) throws -> Detection {
        let contents = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .contentTypeKey], options: [.skipsHiddenFiles])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let subfolders = contents.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let images = contents.filter(isImage)
        if let interpretation = try folderInterpretation(subfolders, title: "Subfolders of \(folder.lastPathComponent)") {
            return .table([interpretation] + nameInterpretations(images))
        }
        if images.isEmpty, subfolders.count == 1 {
            return try detect(folder: subfolders[0])
        }
        return try detect(images: images)
    }

    static func detect(images: [URL]) throws -> Detection {
        switch images.count {
        case 0:
            throw LayoutDetectorError.noImages
        case 1:
            return .pair(images[0], nil)
        case 2:
            let names = images.map { $0.deletingPathExtension().lastPathComponent }
            return looksLikeReference(names[1]) && !looksLikeReference(names[0]) ? .pair(images[1], images[0]) : .pair(images[0], images[1])
        default:
            let oneRow = Interpretation(title: "One row, one column per file", columns: images.map { BatchColumn(name: $0.deletingPathExtension().lastPathComponent, files: ["images": $0]) })
            return .table(nameInterpretations(images) + [oneRow])
        }
    }

    /// One column per folder that has images. `nil` when fewer than two folders have images.
    static func folderInterpretation(_ folders: [URL], title: String) throws -> Interpretation? {
        let columns = try folders.map(BatchColumn.init(folder:)).filter { !$0.files.isEmpty }
        return columns.count >= 2 ? Interpretation(title: title, columns: columns) : nil
    }

    private static func table(_ interpretations: [Interpretation]) throws -> Detection {
        guard !interpretations.isEmpty else {
            throw LayoutDetectorError.noImages
        }
        return .table(interpretations)
    }

    // MARK: - File names

    enum TokenPosition {
        case suffix
        case prefix
    }

    /// Splits file names into a shared key and a variant token, trying the last and the first token.
    /// Best interpretation first; empty when names do not group.
    static func nameInterpretations(_ images: [URL]) -> [Interpretation] {
        // Try each separator alone, so `kitchen_half-res` splits at `_` rather than `-`.
        let separatorChoices = separators.sorted().map { Set([$0]) } + [separators]
        var seen: Set<[BatchColumn]> = []
        var candidates: [(String, [BatchColumn])] = []
        for position in [TokenPosition.suffix, .prefix] {
            for choice in separatorChoices {
                guard let columns = nameColumns(images, position: position, separators: choice), seen.insert(columns).inserted else {
                    continue
                }
                let separatorLabel = choice.count == 1 ? "“\(choice.first.map(String.init) ?? "")”" : "any separator"
                candidates.append(("File name \(position == .suffix ? "suffix" : "prefix"), split at \(separatorLabel)", columns))
            }
        }
        // Prefer a split that yields a reference-like column, then more complete rows. Stable sort keeps suffix first on ties.
        func rank(_ columns: [BatchColumn]) -> (Int, Int) {
            (columns.contains { looksLikeReferenceColumn($0.name) } ? 1 : 0, completeKeyCount(columns))
        }
        return candidates
            .sorted { rank($0.1) > rank($1.1) }
            .map { Interpretation(title: $0.0, columns: $0.1) }
    }

    static func nameColumns(_ images: [URL], position: TokenPosition, separators: Set<Character> = separators) -> [BatchColumn]? {
        var columns: [String: [String: URL]] = [:]
        for url in images {
            let (key, variant) = split(url.deletingPathExtension().lastPathComponent, position: position, separators: separators)
            if columns[variant, default: [:]][key] != nil {
                return nil
            }
            columns[variant, default: [:]][key] = url
        }
        let variants = columns.keys.filter { !$0.isEmpty }
        // Numeric tokens are usually sequence numbers (IMG_0001), not variants.
        guard columns.count >= 2, !variants.contains(where: { $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        var variantCounts: [String: Int] = [:]
        for files in columns.values {
            for key in files.keys {
                variantCounts[key, default: 0] += 1
            }
        }
        let groupedKeys = variantCounts.values.filter { $0 >= 2 }.count
        guard variantCounts.count < images.count, groupedKeys * 2 >= variantCounts.count else {
            return nil
        }
        return columns
            .map { BatchColumn(name: $0.key.isEmpty ? untaggedName : $0.key, files: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func split(_ stem: String, position: TokenPosition, separators: Set<Character> = separators) -> (key: String, variant: String) {
        let index = position == .suffix ? stem.lastIndex(where: separators.contains) : stem.firstIndex(where: separators.contains)
        guard let index, index != stem.startIndex, index != stem.index(before: stem.endIndex) else {
            return (stem, "")
        }
        let before = String(stem[..<index])
        let after = String(stem[stem.index(after: index)...])
        return position == .suffix ? (before, after) : (after, before)
    }

    private static func completeKeyCount(_ columns: [BatchColumn]) -> Int {
        guard let first = columns.first else {
            return 0
        }
        return first.files.keys.filter { key in columns.allSatisfy { $0.files[key] != nil } }.count
    }

    // MARK: - Reference

    public static func guessReferenceIndex(_ names: [String]) -> Int {
        let normalized = names.map(normalize)
        if let index = normalized.firstIndex(where: referenceWords.contains) {
            return index
        }
        if let index = names.firstIndex(of: untaggedName) {
            return index
        }
        if let index = normalized.firstIndex(where: { name in ["reference", "native", "golden", "groundtruth"].contains { name.contains($0) } }) {
            return index
        }
        return 0
    }

    static func looksLikeReferenceColumn(_ name: String) -> Bool {
        name == untaggedName || referenceWords.contains(normalize(name))
    }

    static func looksLikeReference(_ name: String) -> Bool {
        name.split(whereSeparator: separators.contains).contains { referenceWords.contains(normalize(String($0))) }
    }

    private static func normalize(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func isImage(_ url: URL) -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .image) == true
    }
}
