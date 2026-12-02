import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One reference image and the matching file from each candidate folder.
public struct BatchSet: Identifiable, Hashable, Sendable {
    /// Path relative to the reference folder, for example `house/kitchen.png`.
    public var id: String
    public var name: String
    /// Subfolder of the reference folder, or `nil` for top-level files.
    public var group: String?
    public var reference: URL
    /// One entry per candidate folder. `nil` when the folder has no matching file.
    public var candidates: [URL?]
}

public struct BatchCell: Hashable, Sendable {
    public var scores: Scores?
    public var errorMessage: String?

    public init(scores: Scores? = nil, errorMessage: String? = nil) {
        self.scores = scores
        self.errorMessage = errorMessage
    }
}

public struct BatchPlan: Sendable {
    public var referenceFolder: URL
    public var candidateFolders: [URL]
    public var sets: [BatchSet]

    public var columnNames: [String] {
        candidateFolders.map(\.lastPathComponent)
    }

    /// Finds every image under `referenceFolder` (recursively) and matches candidates by relative path.
    public init(referenceFolder: URL, candidateFolders: [URL]) throws {
        self.referenceFolder = referenceFolder
        self.candidateFolders = candidateFolders
        let candidateFiles = try candidateFolders.map { Dictionary(uniqueKeysWithValues: try Self.imageFiles(in: $0).map { ($0.relativePath, $0.url) }) }
        sets = try Self.imageFiles(in: referenceFolder).map { file in
            let components = file.relativePath.split(separator: "/")
            let group = components.count > 1 ? components.dropLast().joined(separator: "/") : nil
            return BatchSet(
                id: file.relativePath,
                name: (String(components.last ?? "") as NSString).deletingPathExtension,
                group: group,
                reference: file.url,
                candidates: candidateFiles.map { $0[file.relativePath] }
            )
        }
    }

    private init(referenceFolder: URL, candidateFolders: [URL], sets: [BatchSet]) {
        self.referenceFolder = referenceFolder
        self.candidateFolders = candidateFolders
        self.sets = sets
    }

    static func empty(referenceFolder: URL, candidateFolders: [URL]) -> Self {
        Self(referenceFolder: referenceFolder, candidateFolders: candidateFolders, sets: [])
    }

    static func imageFiles(in folder: URL) throws -> [(relativePath: String, url: URL)] {
        let folder = folder.standardizedFileURL
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentTypeKey], options: [.skipsHiddenFiles]) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: folder])
        }
        let basePath = folder.path(percentEncoded: false).hasSuffix("/") ? folder.path(percentEncoded: false) : folder.path(percentEncoded: false) + "/"
        var result: [(String, URL)] = []
        for case let url as URL in enumerator {
            guard let type = try url.resourceValues(forKeys: [.contentTypeKey]).contentType, type.conforms(to: .image) else {
                continue
            }
            let path = url.standardizedFileURL.path(percentEncoded: false)
            result.append((String(path.dropFirst(basePath.count)), url))
        }
        return result.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }
}

public enum BatchRunner {
    /// Scores every candidate in `sets`. `onResult` gets `(set index, candidate index, cell)` as results arrive.
    public static func run(_ sets: [BatchSet], maxConcurrency: Int = ProcessInfo.processInfo.activeProcessorCount, onResult: @escaping @Sendable (Int, Int, BatchCell) async -> Void) async {
        let jobs = sets.enumerated().flatMap { setIndex, set in
            set.candidates.enumerated().compactMap { candidateIndex, url in url.map { (setIndex, candidateIndex, set.reference, $0) } }
        }
        await withTaskGroup(of: Void.self) { group in
            var iterator = jobs.makeIterator()
            func addNext() -> Bool {
                guard let (setIndex, candidateIndex, reference, candidate) = iterator.next() else {
                    return false
                }
                group.addTask {
                    guard !Task.isCancelled else {
                        return
                    }
                    await onResult(setIndex, candidateIndex, score(reference, candidate))
                }
                return true
            }
            for _ in 0..<max(1, maxConcurrency) where addNext() {}
            for await _ in group where addNext() {}
        }
    }

    static func score(_ reference: URL, _ candidate: URL) -> BatchCell {
        do {
            return BatchCell(scores: try PairComparison.scores(PairComparison.loadImage(at: reference), PairComparison.loadImage(at: candidate)))
        } catch {
            return BatchCell(errorMessage: error.localizedDescription)
        }
    }
}

public enum Thumbnails {
    public static func thumbnail(for url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
