import Foundation

/// Snapshots live outside user document packages and can be opened as new documents.
public struct DraftRecoveryStore: Sendable {
    public struct Draft {
        public let title: String
        public let savedAt: Date
        public let packageURL: URL
    }

    private struct Metadata: Codable {
        let title: String
        let savedAt: Date
        let original: URL?
    }

    private static let writeLock = NSLock()
    private static let packageName = "Draft.flowdoc"
    private static let metadataName = "source.json"
    public let root: URL

    public init(root: URL) { self.root = root }

    public static func applicationStore() throws -> DraftRecoveryStore {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return DraftRecoveryStore(root: support.appendingPathComponent("Flowrr/Recovery", isDirectory: true))
    }

    public func record(
        _ package: FileWrapper, session: UUID, title: String, original: URL?, capturedAt: Date = .now
    ) throws {
        try Self.writeLock.withLock {
            let directory = root.appendingPathComponent(session.uuidString, isDirectory: true)
            if let previous = try? metadata(in: directory), previous.savedAt > capturedAt { return }
            guard package.isDirectory,
                  let json = package.fileWrappers?[FlowdocPackage.documentFileName],
                  json.isRegularFile,
                  let data = json.regularFileContents else {
                throw FlowdocError.missingDocument(FlowdocPackage.documentFileName)
            }
            if let original, data == Self.documentData(at: original) {
                // An ordinary save has already made this snapshot recoverable from its original.
                if FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.removeItem(at: directory)
                }
                return
            }
            let info = Metadata(title: title, savedAt: capturedAt, original: original)
            package.preferredFilename = Self.packageName
            let wrapper = FileWrapper(directoryWithFileWrappers: [
                Self.packageName: package,
                Self.metadataName: FileWrapper(regularFileWithContents: try JSONEncoder().encode(info))
            ])
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try wrapper.write(to: directory, options: .atomic, originalContentsURL: nil)
        }
    }

    public func availableDrafts() throws -> [Draft] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let directories = try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )
        return directories.compactMap { directory -> Draft? in
            guard UUID(uuidString: directory.lastPathComponent) != nil,
                  let metadata = try? metadata(in: directory) else { return nil }
            let package = directory.appendingPathComponent(Self.packageName, isDirectory: true)
            guard let data = Self.documentData(at: package) else { return nil }
            if let original = metadata.original, data == Self.documentData(at: original) { return nil }
            return Draft(title: metadata.title, savedAt: metadata.savedAt, packageURL: package)
        }
        .sorted { $0.savedAt > $1.savedAt }
    }

    private func metadata(in directory: URL) throws -> Metadata {
        let url = directory.appendingPathComponent(Self.metadataName)
        return try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: url))
    }

    private static func documentData(at url: URL) -> Data? {
        var directory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { return nil }
        let json = directory.boolValue ? url.appendingPathComponent(FlowdocPackage.documentFileName) : url
        return try? Data(contentsOf: json)
    }
}
