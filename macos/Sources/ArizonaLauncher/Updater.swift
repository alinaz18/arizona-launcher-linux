import Foundation

struct Item {
    let rel: String
    let remote: String
    let size: Int
    let hash: String
    let date: Int
}

/// Проверка, скачивание и починка файлов игры (порт Updater из arizona_core.py).
/// Диск macOS обычно не различает регистр, поэтому пути сравниваются в нижнем регистре.
struct Updater {
    let root: URL
    let game: String
    let cdn: [String: String]
    let agent: String
    let variant: String
    let modPaths: Set<String>

    private let fm = FileManager.default

    init(config: Config, game: String, remote: Remote) {
        let settings = config.settings(game, remote)
        root = config.directory(game)
        self.game = game
        cdn = remote.games[game]?.cdn ?? [:]
        agent = remote.userAgent
        variant = settings.options["newGraphics"] == true ? "future" : "default"
        modPaths = Set(settings.mods.values.flatMap { $0.files }.map { $0.lowercased() })
    }

    func manifest() async throws -> (JSON, String) {
        var last: Error = Failure("Нет адреса CDN")
        for key in ["main", "reserve"] {
            guard let base = cdn[key] else { continue }
            do {
                let data = try await httpData(base + "/game.json", agent: agent, timeout: 30)
                if let json = try JSONSerialization.jsonObject(with: data) as? JSON { return (json, base) }
            } catch {
                last = error
            }
        }
        throw Failure("Не удалось получить список файлов игры: \(last.localizedDescription)")
    }

    /// full — считать MD5 всех файлов; repair — дополнительно удалить лишнее.
    func plan(_ manifest: JSON, full: Bool, repair: Bool, progress: (Int, Int) -> Void) throws -> [Item] {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        // удалять что-либо можно только там, где лежит игра, а не в случайно выбранной папке
        let mayDelete = fm.fileExists(atPath: root.appendingPathComponent("gta_sa.exe").path)

        var files: [(node: JSON, rel: String, remote: String)] = []
        var expected = Set<String>()
        var pure: [String] = []

        func walk(_ node: JSON, _ parent: String) {
            for child in node.list("data") {
                let type = child.str("type")
                if type.isEmpty {
                    walk(child, parent)
                    continue
                }
                let tag = child.str("variant_tag")
                if game == "arizona" && !tag.isEmpty && tag != variant { continue }
                let name = child.str("name")
                let local = child.str("install_as").isEmpty ? name : child.str("install_as")
                guard safeName(local), safeName(name) else { continue }
                let rel = parent.isEmpty ? local : parent + "/" + local
                let remote = parent.isEmpty ? name : parent + "/" + name
                if type == "delete" {
                    let url = root.appendingPathComponent(rel)
                    if mayDelete, let info = attributes(url), !info.isDirectory, info.modified < child.int("date_change") {
                        try? fm.removeItem(at: url)
                    }
                    continue
                }
                expected.insert(rel.lowercased())
                if type == "dir" || child["data"] is [Any] {
                    try? fm.createDirectory(at: root.appendingPathComponent(rel), withIntermediateDirectories: true)
                    if child.bool("pure") { pure.append(rel) }
                    walk(child, rel)
                } else {
                    files.append((child, rel, remote))
                }
            }
        }
        walk(manifest, "")
        if files.isEmpty { throw Failure("Список файлов игры пуст") }

        if mayDelete {
            for rel in pure { removeExtra(in: rel, expected: expected, keep: []) }
        }
        var need: [Item] = []
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            if let item = try check(file.node, file.rel, file.remote, full: full) { need.append(item) }
            if index % 50 == 0 || index == files.count - 1 { progress(index + 1, files.count) }
        }
        if repair && mayDelete {
            removeExtra(in: "", expected: expected,
                        keep: ["cef/cache", "azvoice", "moonloader/config", "moonloader/resources", "mods/mods.img"])
        }
        return need
    }

    private func attributes(_ url: URL) -> (size: Int, modified: Int, isDirectory: Bool)? {
        guard let a = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        return ((a[.size] as? NSNumber)?.intValue ?? 0,
                Int((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0),
                a[.type] as? FileAttributeType == .typeDirectory)
    }

    private func setDate(_ url: URL, _ date: Int) {
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(date))], ofItemAtPath: url.path)
    }

    private func check(_ node: JSON, _ rel: String, _ remote: String, full: Bool) throws -> Item? {
        let url = root.appendingPathComponent(rel)
        let item = Item(rel: rel, remote: remote, size: node.int("size"), hash: node.str("hash"), date: node.int("date_change"))
        guard let info = attributes(url) else { return item }
        if info.isDirectory {
            try fm.removeItem(at: url)
            return item
        }
        if modPaths.contains(rel.lowercased()) { return nil }  // файл заменён модом
        let type = node.str("type")
        if type == "res" && !full { return nil }  // игра меняет его сама: важно только наличие
        if info.size != item.size { return item }
        if full || info.modified != item.date {
            if try md5(of: url) != item.hash { return item }
            setDate(url, item.date)
        }
        return nil
    }

    private func removeExtra(in folder: String, expected: Set<String>, keep: [String]) {
        let base = folder.isEmpty ? root : root.appendingPathComponent(folder)
        guard let walker = fm.enumerator(atPath: base.path) else { return }
        var extra: [String] = []
        while let path = walker.nextObject() as? String {
            let rel = folder.isEmpty ? path : folder + "/" + path
            let low = rel.lowercased()
            if expected.contains(low) || modPaths.contains(low) { continue }
            if keep.contains(where: { low == $0 || low.hasPrefix($0 + "/") }) { continue }
            let parentOfNeeded = keep.contains { $0.hasPrefix(low + "/") }
                || expected.contains { $0.hasPrefix(low + "/") }
                || modPaths.contains { $0.hasPrefix(low + "/") }
            if !parentOfNeeded { extra.append(rel) }
        }
        for rel in extra.reversed() { try? fm.removeItem(at: root.appendingPathComponent(rel)) }
    }

    func download(_ items: [Item], base: String, threads: Int, progress: @escaping (Int) -> Void) async throws {
        let total = items.reduce(0) { $0 + $1.size }
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage, free > 0, free < Int64(total) {
            throw Failure("Недостаточно места на диске: нужно \(byteText(total))")
        }
        let reserve = cdn["reserve"] ?? base
        var queue = items.sorted { $0.size > $1.size }.makeIterator()
        var done = 0
        try await withThrowingTaskGroup(of: Int.self) { group in
            func addNext() {
                guard let item = queue.next() else { return }
                group.addTask { try await fetch(item, [base, base, reserve, reserve]) }
            }
            for _ in 0..<max(1, min(threads, 16)) { addNext() }
            while let size = try await group.next() {
                done += size
                progress(done)
                addNext()
            }
        }
    }

    private func fetch(_ item: Item, _ bases: [String]) async throws -> Int {
        let target = root.appendingPathComponent(item.rel)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        var last: Error = Failure("неизвестная ошибка")
        for base in bases {
            try Task.checkCancellation()
            do {
                guard let url = URL(string: base + "/game/" + encodedPath(item.remote)) else { throw Failure("неверный адрес") }
                var request = URLRequest(url: url)
                request.setValue(agent, forHTTPHeaderField: "User-Agent")
                let (temp, response) = try await URLSession.shared.download(for: request)
                defer { try? fm.removeItem(at: temp) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("ошибка HTTP") }
                if !item.hash.isEmpty, try md5(of: temp) != item.hash { throw Failure("контрольная сумма не совпала") }
                try? fm.removeItem(at: target)
                try fm.moveItem(at: temp, to: target)
                setDate(target, item.date)
                return item.size
            } catch {
                try Task.checkCancellation()
                last = error
            }
        }
        throw Failure("Ошибка при скачивании \(item.rel): \(last.localizedDescription)")
    }
}

func byteText(_ n: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
}
