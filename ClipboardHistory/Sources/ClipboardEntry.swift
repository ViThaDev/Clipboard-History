import AppKit
import Combine
import CryptoKit
import Foundation

enum ClipboardEntryKind: String, Codable {
    case text
    case image
    case files
    case generic
}

enum ClipboardOperation: String, Codable {
    case copy
    case cut
}

struct PasteboardRepresentation: Codable, Equatable {
    let type: String
    let data: Data
}

struct PasteboardSnapshot: Codable, Equatable {
    let items: [[PasteboardRepresentation]]
    let fileURLs: [String]

    static func capture(from pasteboard: NSPasteboard) -> PasteboardSnapshot? {
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.sorted { $0.rawValue < $1.rawValue }.compactMap { type in
                item.data(forType: type).map { PasteboardRepresentation(type: type.rawValue, data: $0) }
            }
        }.filter { !$0.isEmpty }
        guard !items.isEmpty else { return nil }

        let fileURLs = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? [])
            .filter(\.isFileURL)
            .map(\.path)
        return PasteboardSnapshot(items: items, fileURLs: fileURLs)
    }

    @discardableResult
    func restore(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        let restoredItems = items.map { representations -> NSPasteboardItem in
            let item = NSPasteboardItem()
            representations.forEach { representation in
                item.setData(representation.data, forType: NSPasteboard.PasteboardType(representation.type))
            }
            return item
        }
        return pasteboard.writeObjects(restoredItems)
    }

    var text: String? {
        guard let data = data(for: .string) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    var imageData: Data? {
        if let png = data(for: .png) { return png }
        guard let tiff = data(for: .tiff), let representation = NSBitmapImageRep(data: tiff) else { return nil }
        return representation.representation(using: .png, properties: [:])
    }

    var typeNames: [String] {
        Array(Set(items.flatMap { $0.map(\.type) })).sorted()
    }

    private func data(for type: NSPasteboard.PasteboardType) -> Data? {
        items.lazy.flatMap { $0 }.first(where: { $0.type == type.rawValue })?.data
    }
}

struct ClipboardEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let kind: ClipboardEntryKind
    var text: String?
    var imageFilename: String?
    var fileURLs: [String]?
    var snapshotFilename: String?
    var operation: ClipboardOperation?
    var requiresFinderMove: Bool?
    var genericTypeNames: [String]?
    let fingerprint: String
    var createdAt: Date
    var isPinned: Bool

    init(
        id: UUID = UUID(),
        kind: ClipboardEntryKind,
        text: String? = nil,
        imageFilename: String? = nil,
        fileURLs: [String]? = nil,
        snapshotFilename: String? = nil,
        operation: ClipboardOperation? = nil,
        requiresFinderMove: Bool? = nil,
        genericTypeNames: [String]? = nil,
        fingerprint: String,
        createdAt: Date = .now,
        isPinned: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.imageFilename = imageFilename
        self.fileURLs = fileURLs
        self.snapshotFilename = snapshotFilename
        self.operation = operation
        self.requiresFinderMove = requiresFinderMove
        self.genericTypeNames = genericTypeNames
        self.fingerprint = fingerprint
        self.createdAt = createdAt
        self.isPinned = isPinned
    }

    var effectiveOperation: ClipboardOperation { operation ?? .copy }

    var previewText: String {
        switch kind {
        case .text:
            return (text ?? "").replacingOccurrences(of: "\n", with: " ")
        case .image:
            return "Image"
        case .files:
            let names = (fileURLs ?? []).map { URL(fileURLWithPath: $0).lastPathComponent }
            return names.count == 1 ? names[0] : "\(names.count) files and folders"
        case .generic:
            return "Clipboard item"
        }
    }
}

enum CapturedClipboardContent {
    case text(String)
    case image(Data)
    case pasteboard(PasteboardSnapshot, ClipboardOperation, requiresFinderMove: Bool = false)

    var fingerprint: String {
        let source: Data
        switch self {
        case let .text(value):
            source = Data("text:\(value)".utf8)
        case let .image(data):
            source = Data("image:".utf8) + data
        case let .pasteboard(snapshot, operation, requiresFinderMove):
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            source = Data("pasteboard:\(operation.rawValue):\(requiresFinderMove):".utf8) + ((try? encoder.encode(snapshot)) ?? Data())
        }
        return SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
final class ClipboardHistoryStore: ObservableObject {
    static let maximumEntries = 50

    @Published private(set) var entries: [ClipboardEntry] = []
    private let fileManager: FileManager
    private let storageDirectory: URL
    private let indexURL: URL
    private let imagesDirectory: URL
    private let snapshotsDirectory: URL
    private var ignoredPasteboardChangeCount: Int?

    init(fileManager: FileManager = .default, storageDirectory: URL? = nil) {
        self.fileManager = fileManager
        let base = storageDirectory ?? Self.defaultStorageDirectory(fileManager: fileManager)
        self.storageDirectory = base
        self.indexURL = base.appendingPathComponent("history.json")
        self.imagesDirectory = base.appendingPathComponent("Images", isDirectory: true)
        self.snapshotsDirectory = base.appendingPathComponent("Pasteboards", isDirectory: true)
        createDirectories()
        load()
    }

    func add(_ content: CapturedClipboardContent) {
        let fingerprint = content.fingerprint
        if let existingIndex = entries.firstIndex(where: { $0.fingerprint == fingerprint }) {
            var existing = entries.remove(at: existingIndex)
            existing.createdAt = .now
            entries.insert(existing, at: 0)
            save()
            return
        }

        let entry: ClipboardEntry
        switch content {
        case let .text(value):
            entry = ClipboardEntry(kind: .text, text: value, fingerprint: fingerprint)
        case let .image(data):
            guard let filename = writeImage(data) else { return }
            entry = ClipboardEntry(kind: .image, imageFilename: filename, fingerprint: fingerprint)
        case let .pasteboard(snapshot, operation, requiresFinderMove):
            guard let snapshotFilename = writeSnapshot(snapshot) else { return }
            if !snapshot.fileURLs.isEmpty {
                entry = ClipboardEntry(kind: .files, fileURLs: snapshot.fileURLs, snapshotFilename: snapshotFilename, operation: operation, requiresFinderMove: requiresFinderMove, fingerprint: fingerprint)
            } else if let text = snapshot.text, !text.isEmpty {
                entry = ClipboardEntry(kind: .text, text: text, snapshotFilename: snapshotFilename, operation: operation, fingerprint: fingerprint)
            } else if let data = snapshot.imageData, let imageFilename = writeImage(data) {
                entry = ClipboardEntry(kind: .image, imageFilename: imageFilename, snapshotFilename: snapshotFilename, operation: operation, fingerprint: fingerprint)
            } else {
                entry = ClipboardEntry(kind: .generic, snapshotFilename: snapshotFilename, operation: operation, genericTypeNames: snapshot.typeNames, fingerprint: fingerprint)
            }
        }
        entries.insert(entry, at: 0)
        enforceMaximumEntries()
        save()
    }

    func togglePin(_ entry: ClipboardEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].isPinned.toggle()
        save()
    }

    func remove(_ entry: ClipboardEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let removed = entries.remove(at: index)
        deleteAssets(for: removed)
        save()
    }

    func clearAll() {
        let removed = entries
        entries.removeAll()
        removed.forEach(deleteAssets(for:))
        save()
    }

    func image(for entry: ClipboardEntry) -> NSImage? {
        guard let filename = entry.imageFilename else { return nil }
        return NSImage(contentsOf: imagesDirectory.appendingPathComponent(filename))
    }

    func imageData(for entry: ClipboardEntry) -> Data? {
        guard let filename = entry.imageFilename else { return nil }
        return try? Data(contentsOf: imagesDirectory.appendingPathComponent(filename))
    }

    func fileIcon(for entry: ClipboardEntry) -> NSImage? {
        guard let path = entry.fileURLs?.first else { return nil }
        return NSWorkspace.shared.icon(forFile: path)
    }

    func snapshot(for entry: ClipboardEntry) -> PasteboardSnapshot? {
        guard let filename = entry.snapshotFilename,
              let data = try? Data(contentsOf: snapshotsDirectory.appendingPathComponent(filename)) else { return nil }
        return try? JSONDecoder().decode(PasteboardSnapshot.self, from: data)
    }

    func sequenceNumber(for entry: ClipboardEntry) -> Int? {
        entries.reversed().firstIndex(where: { $0.id == entry.id }).map { $0 + 1 }
    }

    /// Returns a recent entry using the one-based position shown by Command-1 through Command-5.
    func entryForQuickPaste(slot: Int) -> ClipboardEntry? {
        guard slot > 0, slot <= entries.count else { return nil }
        return entries[slot - 1]
    }

    func markPasteboardChangeIgnored(changeCount: Int) {
        ignoredPasteboardChangeCount = changeCount
    }

    /// Consumes the marker for the exact pasteboard write made by this app.
    /// A newer, unrelated clipboard change is never ignored.
    func consumeIgnoredPasteboardChange(changeCount: Int) -> Bool {
        guard let ignoredPasteboardChangeCount else { return false }
        self.ignoredPasteboardChangeCount = nil
        return ignoredPasteboardChangeCount == changeCount
    }

    func save() {
        do {
            let data = try JSONEncoder().encode(entries)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            assertionFailure("Unable to save clipboard history: \(error.localizedDescription)")
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        do {
            entries = try JSONDecoder().decode([ClipboardEntry].self, from: data).filter { entry in
                let imageExists = entry.imageFilename.map { fileManager.fileExists(atPath: imagesDirectory.appendingPathComponent($0).path) } ?? true
                let snapshotExists = entry.snapshotFilename.map { fileManager.fileExists(atPath: snapshotsDirectory.appendingPathComponent($0).path) } ?? true
                return imageExists && snapshotExists
            }
        } catch {
            entries = []
        }
    }

    private func enforceMaximumEntries() {
        while entries.count > Self.maximumEntries {
            guard let index = entries.lastIndex(where: { !$0.isPinned }) else { break }
            let removed = entries.remove(at: index)
            deleteAssets(for: removed)
        }
    }

    private func writeImage(_ data: Data) -> String? {
        let filename = "\(UUID().uuidString).png"
        do {
            try data.write(to: imagesDirectory.appendingPathComponent(filename), options: .atomic)
            return filename
        } catch {
            return nil
        }
    }

    private func writeSnapshot(_ snapshot: PasteboardSnapshot) -> String? {
        let filename = "\(UUID().uuidString).json"
        do {
            try JSONEncoder().encode(snapshot).write(to: snapshotsDirectory.appendingPathComponent(filename), options: .atomic)
            return filename
        } catch {
            return nil
        }
    }

    private func deleteAssets(for entry: ClipboardEntry) {
        if let filename = entry.imageFilename {
            try? fileManager.removeItem(at: imagesDirectory.appendingPathComponent(filename))
        }
        if let filename = entry.snapshotFilename {
            try? fileManager.removeItem(at: snapshotsDirectory.appendingPathComponent(filename))
        }
    }

    private func createDirectories() {
        try? fileManager.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: snapshotsDirectory, withIntermediateDirectories: true)
    }

    private static func defaultStorageDirectory(fileManager: FileManager) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("ClipboardHistory", isDirectory: true)
    }
}
