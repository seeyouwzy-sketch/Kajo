import Darwin
import Foundation

extension ConfigPatchManager {
    // Never adopt existing directories based just on their name. Only files
    // recorded by an earlier Kajo install can be removed or upgraded.
    func verifyFiles(at target: URL, expected: [String: String]) throws {
        guard !expected.isEmpty else { throw ConfigPatchError.corruptedLedger("插件记录为空") }
        for (name, sha) in expected {
            guard safePluginPath(name),
                Self.sha256Hex(try readTarget(target.appendingPathComponent(name))) == sha
            else { throw ConfigPatchError.writeFailed("本地插件有手动改动，已保留") }
        }
    }

    private func safePluginPath(_ name: String) -> Bool {
        !name.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
            && !name.contains("\0")
    }

    private func folderHash(_ files: [String: String]) -> String {
        Self.sha256Hex(Data(files.keys.sorted().map { $0 + "=" + (files[$0] ?? "") }.joined(separator: "\n").utf8))
    }

    private func removeOwned(_ files: [String: String], from folder: URL) throws {
        let fm = FileManager.default
        try ensureNoSymlinks(from: home, to: folder)
        var directories = Set<URL>()
        for (name, sha) in files {
            guard safePluginPath(name) else { throw ConfigPatchError.corruptedLedger(ledgerURL.path) }
            let file = folder.appendingPathComponent(name)
            try ensureNoSymlinks(from: home, to: file)
            directories.insert(file.deletingLastPathComponent())
            if fm.fileExists(atPath: file.path), Self.sha256Hex(try readTarget(file)) == sha {
                guard unlink(file.path) == 0 else { throw ConfigPatchError.writeFailed("插件文件无法移除") }
            }
        }
        // rmdir succeeds only on empty directories, even if the user added files.
        for dir in directories.sorted(by: { $0.path.count > $1.path.count }) { _ = rmdir(dir.path) }
        _ = rmdir(folder.path)
    }

    func uninstall(_ plugin: KajoPluginExport, entry: ConfigLedgerEntry, at target: URL) throws {
        guard entry.targetPath == target.path, target.lastPathComponent == plugin.rawValue,
            let hashes = entry.pluginFiles, !hashes.isEmpty, folderHash(hashes) == entry.afterSHA256,
            !entry.existedBefore, entry.backupFile == nil
        else { throw ConfigPatchError.corruptedLedger(ledgerURL.path) }
        try removeOwned(hashes, from: target)
    }

    func install(_ plugin: KajoPluginExport, for kind: ManagedConfigKind) throws -> ConfigLedgerEntry {
        let target = kind.targetURL(home: home)
        let parent = target.deletingLastPathComponent()
        let fm = FileManager.default
        let previous = try loadLedgerStrict()
        let old = previous.first { $0.id == kind.rawValue }
        try ensureNoSymlinks(from: home, to: target)
        let files = try plugin.package(executable: executablePath)
        let hashes = files.mapValues(Self.sha256Hex)
        let exists = fm.fileExists(atPath: target.path)
        if exists {
            guard let old, old.targetPath == target.path, let prior = old.pluginFiles,
                folderHash(prior) == old.afterSHA256
            else {
                throw ConfigPatchError.writeFailed("同名插件已存在，未覆盖")
            }
            try verifyFiles(at: target, expected: prior)
            if prior == hashes { return old }
            guard let items = fm.subpaths(atPath: target.path),
                Set(items)
                    == Set(prior.keys).union(
                        prior.keys.map { ($0 as NSString).deletingLastPathComponent }.filter { !$0.isEmpty })
            else { throw ConfigPatchError.writeFailed("插件目录有其他文件，已保留") }
        }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try ensureNoSymlinks(from: home, to: parent)
        let stage = parent.appendingPathComponent(".kajo-" + UUID().uuidString)
        guard mkdir(stage.path, 0o700) == 0 else { throw ConfigPatchError.writeFailed("无法准备插件目录") }
        var installing = true
        defer { if installing { try? fm.removeItem(at: stage) } }
        for (name, data) in files {
            guard safePluginPath(name) else { throw ConfigPatchError.invalidExecutablePath }
            let file = stage.appendingPathComponent(name)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .withoutOverwriting)
        }
        try verifyFiles(at: stage, expected: hashes)
        let entry = ConfigLedgerEntry(
            id: kind.rawValue, provider: kind.providerName, title: kind.title,
            targetPath: target.path, summary: kind.summary, marker: kind.marker, appliedAt: now(), existedBefore: false,
            beforeSHA256: nil, afterSHA256: folderHash(hashes), backupFile: nil, beforePreview: "原目录不存在",
            afterPreview: plugin.title, ownedCommand: executablePath, pluginFiles: hashes)
        try saveLedger(previous.filter { $0.id != entry.id } + [entry])
        do {
            try ensureNoSymlinks(from: home, to: target)
            if exists, let prior = old?.pluginFiles { try verifyFiles(at: target, expected: prior) }
            guard renamex_np(stage.path, target.path, UInt32(exists ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
                throw ConfigPatchError.writeFailed("插件目录发生变化，请重试")
            }
            installing = false
        } catch {
            try saveLedger(previous)
            throw error
        }
        if exists, let prior = old?.pluginFiles { try? removeOwned(prior, from: stage) }
        return entry
    }
}
