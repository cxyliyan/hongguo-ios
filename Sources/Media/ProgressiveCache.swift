// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit

/// Verified, reusable encrypted ranges. A partial movie is never mistaken for a complete MP4.
actor ProgressiveCache {
    static let shared: ProgressiveCache = {
        let saved = UserDefaults.standard.integer(forKey: "videoCacheLimitMB")
        let megabytes = [256, 512, 1024].contains(saved) ? saved : 512
        return ProgressiveCache(limit: megabytes * 1024 * 1024)
    }()
    static let blockSize = 256 * 1024
    private let root: URL
    private var limit: Int
    private var leases: [String: Int] = [:]
    private let fm = FileManager.default
    private let includesLegacy: Bool
    private var legacyBytes = 0
    // Scan once, not once for every 256 KB write across a multi-episode window.
    private var indexed = false
    private var sizes: [String: Int] = [:]
    private var accessed: [String: Date] = [:]

    init(root: URL? = nil, limit: Int = MP4Processor.maximumBytes) {
        self.root = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ProgressiveMedia-v1", isDirectory: true)
        self.includesLegacy = root == nil
        self.limit = limit
    }

    private func indexIfNeeded() throws {
        guard !indexed else { return }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for folder in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let key = folder.lastPathComponent
            guard valid(key) else { continue }
            let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            sizes[key] = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            accessed[key] = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        indexed = true
    }

    private func remove(_ key: String) throws {
        guard valid(key), leases[key] == nil else { return }
        let dir = root.appendingPathComponent(key)
        if fm.fileExists(atPath: dir.path) { try fm.removeItem(at: dir) }
        sizes[key] = nil
        accessed[key] = nil
    }

    private func makeRoom(for bytes: Int, excluding key: String? = nil) throws -> Bool {
        try indexIfNeeded()
        var used = sizes.values.reduce(legacyBytes, +)
        if used + bytes <= limit { return true }
        for old in sizes.keys.sorted(by: { accessed[$0, default: .distantPast] < accessed[$1, default: .distantPast] })
            where old != key && leases[old] == nil {
            let size = sizes[old] ?? 0
            try remove(old)
            used -= size
            if used + bytes <= limit { return true }
        }
        return false
    }

    func setLimit(_ bytes: Int) async {
        guard bytes > 0 else { return }
        limit = bytes
        if includesLegacy { legacyBytes = await MediaPreparer.shared.trimLegacyCache(to: limit / 4) }
        _ = try? makeRoom(for: 0)
    }

    func acquire(_ key: String) async {
        leases[key, default: 0] += 1
        if includesLegacy { legacyBytes = await MediaPreparer.shared.trimLegacyCache(to: limit / 4) }
    }
    func release(_ key: String, discard: Bool = false) {
        let value = leases[key, default: 0] - 1
        if value > 0 { leases[key] = value; return }
        leases[key] = nil
        if discard { try? remove(key) }
        _ = try? makeRoom(for: 0)
    }
    func read(key: String, block: Int, expected: Int) -> Data? {
        guard valid(key), block >= 0, expected > 0, expected <= Self.blockSize else { return nil }
        let folder = root.appendingPathComponent(key), file = folder.appendingPathComponent("\(block).chunk")
        guard let size = (try? fm.attributesOfItem(atPath: file.path)[.size]) as? NSNumber else { return nil }
        guard size.intValue == expected + 32, let envelope = try? Data(contentsOf: file),
              envelope.count == expected + 32, Data(SHA256.hash(data: envelope.dropFirst(32))) == envelope.prefix(32) else {
            if (try? fm.removeItem(at: file)) != nil { sizes[key] = max(0, (sizes[key] ?? 0) - size.intValue) }
            return nil
        }
        accessed[key] = Date()
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
        return Data(envelope.dropFirst(32))
    }

    @discardableResult
    func store(_ bytes: Data, key: String, block: Int) throws -> Bool {
        guard valid(key), block >= 0, !bytes.isEmpty, bytes.count <= Self.blockSize else { throw MediaError.invalidMedia }
        let folder = root.appendingPathComponent(key, isDirectory: true)
        let file = folder.appendingPathComponent("\(block).chunk")
        let existing = ((try? fm.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.intValue ?? 0
        let needed = bytes.count + 32 - existing
        // Streaming still works from memory when every cache directory is in use.
        guard try makeRoom(for: needed, excluding: key) else { return false }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try (Data(SHA256.hash(data: bytes)) + bytes).write(to: file, options: .atomic)
        sizes[key, default: 0] += needed
        accessed[key] = Date()
        return true
    }
    func clear() throws {
        guard fm.fileExists(atPath: root.path) else { return }
        for folder in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try remove(folder.lastPathComponent)
        }
        indexed = false
        sizes.removeAll()
        accessed.removeAll()
    }
    private func valid(_ key: String) -> Bool { key.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
}
