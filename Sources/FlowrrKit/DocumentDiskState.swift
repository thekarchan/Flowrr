import CryptoKit
import Foundation

public enum DocumentDiskError: LocalizedError {
    case changedOutsideApp

    public var errorDescription: String? {
        FlowrrStrings.text("磁盘上的文档已更改。请先在文档窗口选择如何处理。")
    }
}

/// Tracks the disk revision accepted by an open document. Access is synchronized
/// because SwiftUI can construct the package for a save on a background thread.
public final class DocumentDiskState: @unchecked Sendable {
    public enum Revision: Equatable, Sendable {
        case missing
        case content(SHA256.Digest)
    }

    private let lock = NSLock()
    private var url: URL?
    private var accepted: Revision?
    private var pending: [Revision] = []

    public init(source: Data? = nil) {
        accepted = source.map(Self.revision(for:))
    }

    public func attach(to url: URL?) throws {
        let previous = lock.withLock { self.url }
        guard previous != url else { return }
        let initial = try url.map(Self.readRevision)
        lock.withLock {
            self.url = url
            if previous != nil || accepted == nil {
                accepted = initial
                pending.removeAll()
            }
        }
    }

    public func unrecognizedRevision() throws -> Revision? {
        guard let url = lock.withLock({ self.url }) else { return nil }
        let revision = try Self.readRevision(url)
        return lock.withLock {
            guard self.url == url else { return nil }
            if revision == accepted { return nil }
            if let index = pending.lastIndex(of: revision) {
                accepted = revision
                pending.removeFirst(index + 1)
                return nil
            }
            return revision
        }
    }

    public func allowRevision(_ revision: Revision) {
        lock.withLock {
            accepted = revision
            pending.removeAll()
        }
    }

    public func matchesDisk(_ data: Data) throws -> Bool {
        guard let url = lock.withLock({ self.url }) else { return false }
        return try Self.readRevision(url) == Self.revision(for: data)
    }

    public func prepareWrite(_ data: Data) throws {
        if try unrecognizedRevision() != nil {
            throw DocumentDiskError.changedOutsideApp
        }
        let revision = Self.revision(for: data)
        lock.withLock {
            if revision != accepted, !pending.contains(revision) { pending.append(revision) }
            if pending.count > 4 { pending.removeFirst(pending.count - 4) }
        }
    }

    private static func revision(for data: Data) -> Revision {
        .content(SHA256.hash(data: data))
    }

    private static func readRevision(_ url: URL) throws -> Revision {
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return .missing
        }
        let json = isDirectory.boolValue ? url.appendingPathComponent(FlowdocPackage.documentFileName) : url
        do {
            return revision(for: try Data(contentsOf: json))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        }
    }
}
