import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One reference image and the matching file from each candidate column.
public struct BatchSet: Identifiable, Hashable, Sendable {
    /// Match key, for example `house/kitchen`.
    public var id: String
    public var name: String
    /// Folder part of the key, or `nil` for top-level files.
    public var group: String?
    public var reference: URL
    /// One entry per candidate column. `nil` when the column has no matching file.
    public var candidates: [URL?]
}

/// A named set of images keyed by match key (relative path without extension, or the shared part of a file name).
public struct BatchColumn: Hashable, Sendable {
    public var name: String
    public var files: [String: URL]

    public init(name: String, files: [String: URL]) {
        self.name = name
        self.files = files
    }

    /// Every image under `folder`, keyed by relative path without extension.
    public init(folder: URL) throws {
        name = folder.lastPathComponent
        files = Dictionary(try BatchPlan.imageFiles(in: folder).map { (($0.relativePath as NSString).deletingPathExtension, $0.url) }) { first, _ in first }
    }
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
    public var referenceName: String
    /// Candidate column names, in column order.
    public var columnNames: [String]
    public var sets: [BatchSet]

    /// One set per file in the reference column. Candidates are matched by key.
    public init(reference: BatchColumn, candidates: [BatchColumn]) {
        referenceName = reference.name
        columnNames = candidates.map(\.name)
        sets = reference.files.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { key in
            guard let url = reference.files[key] else {
                return nil
            }
            let components = key.split(separator: "/")
            return BatchSet(
                id: key,
                name: String(components.last ?? ""),
                group: components.count > 1 ? components.dropLast().joined(separator: "/") : nil,
                reference: url,
                candidates: candidates.map { $0.files[key] }
            )
        }
    }

    public init(referenceFolder: URL, candidateFolders: [URL]) throws {
        self.init(reference: try BatchColumn(folder: referenceFolder), candidates: try candidateFolders.map(BatchColumn.init(folder:)))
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
