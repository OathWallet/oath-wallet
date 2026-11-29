import Foundation
import OathDiagnostics

struct OathSwapCatalogEntry<Value: Sendable>: Sendable {
    let date: Date
    let value: Value

    func isFresh(at now: Date, for interval: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(date)
        return age >= 0 && age < interval
    }
}

extension OathSwapCatalogEntry: Codable where Value: Codable {}

/// Only public chain and token catalogs live on disk. The catalog actor owns all file access.
struct OathSwapCatalogStorage: Sendable {
    let directory: URL?
    private let maxFileBytes = 64 * 1024 * 1024
    private let budget = 96 * 1024 * 1024

    func read<Value: Codable & Sendable>(_ type: Value.Type, file: String) -> OathSwapCatalogEntry<Value>? {
        guard let url = directory?.appendingPathComponent(file) else { return nil }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard (1...maxFileBytes).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode(OathSwapCatalogEntry<Value>.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return nil // First use and system cache eviction are expected.
        } catch {
            OathDiagnostics.record(error, component: "swap", operation: "read_catalog_cache")
            return nil
        }
    }

    func write<Value: Codable & Sendable>(_ value: Value, date: Date, file: String) {
        guard let directory else { return }
        do {
            let data = try JSONEncoder().encode(OathSwapCatalogEntry(date: date, value: value))
            guard data.count <= maxFileBytes else { return }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(file)
            try data.write(to: url, options: .atomic)
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
                .filter { $0.lastPathComponent.hasPrefix("tokens-") }
                .map { ($0, try $0.resourceValues(forKeys: keys)) }
                .sorted { ($0.1.contentModificationDate ?? .distantPast) < ($1.1.contentModificationDate ?? .distantPast) }
            var bytes = files.reduce(0) { $0 + ($1.1.fileSize ?? 0) }
            for (candidate, info) in files where bytes > budget && candidate != url {
                try FileManager.default.removeItem(at: candidate)
                bytes -= info.fileSize ?? 0
            }
        } catch {
            OathDiagnostics.record(error, component: "swap", operation: "write_catalog_cache")
        }
    }
}
