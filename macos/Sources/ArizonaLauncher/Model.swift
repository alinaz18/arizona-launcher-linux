import AppKit
import SwiftUI

struct Server: Identifiable {
    let raw: JSON
    var number: Int { raw.int("number") }
    var id: Int { number }
    var name: String { raw.str("name") }
    var online: Int { raw.int("online") }
    var maxPlayers: Int { raw.int("maxplayers") }
    var queue: Int { raw.int("queue") }
    var address: String { raw.str("ip") + ":" + raw.str("port") }
    var recommended: Bool { raw.bool("recomend") }
    var bonus: String {
        var parts: [String] = []
        if raw.int("experienceMultiplier") > 1 { parts.append("опыт x\(raw.int("experienceMultiplier"))") }
        if raw.int("donateMultiplier") > 1 { parts.append("донат x\(raw.int("donateMultiplier"))") }
        return parts.joined(separator: ", ")
    }
}

struct News: Identifiable {
    let id: Int
    let raw: JSON
}

struct Mod: Identifiable {
    let raw: JSON
    var id: Int { raw.int("id") }
    var title: String { raw.str("title") }
    var version: String { raw.str("version") }
}

enum Stage { case idle, checking, needInstall, needUpdate, downloading, ready, setup, running }

@MainActor
final class Model: ObservableObject {
    @Published var config = Config.load()
    @Published var remote = Remote()
    @Published var servers: [Server] = []
    @Published var news: [News] = []
    @Published var mods: [Mod] = []
    @Published var selection: Int?
    @Published var stage = Stage.idle
    @Published var status = "Загрузка…"
    @Published var detail = ""
    @Published var progress = 0.0
    @Published var busyMod: Int?

    private var pending: [Item] = []
    private var base = ""
    private var task: Task<Void, Never>?

    var game: String { remote.games[config.game] == nil ? "arizona" : config.game }
    var definition: GameDefinition { remote.games[game]! }
    var settings: GameSettings {
        get { config.settings(game, remote) }
        set {
            config.games[game] = newValue
            config.save()
        }
    }
    var busy: Bool { [.checking, .downloading, .setup].contains(stage) }
    var selected: Server? { servers.first { $0.id == selection } }
    var runner: WineRunner { WineRunner(config: config) }

    init() {
        if let data = try? Data(contentsOf: Paths.data.appendingPathComponent("remote.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? JSON {
            remote.apply(json)
        }
        Task {
            await refreshRemote()
            await gameChanged()
        }
    }

    private func refreshRemote() async {
        let url = "https://raw.githubusercontent.com/alinaz18/arizona-launcher-linux/main/remote.json"
        guard let data = try? await httpData(url, agent: remote.userAgent, timeout: 8),
              let json = try? JSONSerialization.jsonObject(with: data) as? JSON else { return }
        remote.apply(json)
        try? FileManager.default.createDirectory(at: Paths.data, withIntermediateDirectories: true)
        try? data.write(to: Paths.data.appendingPathComponent("remote.json"))
    }

    func gameChanged() async {
        config.save()
        servers = []
        news = []
        mods = []
        selection = nil
        check()
        await loadServers()
        await loadNews()
        await loadMods()
    }

    func loadServers() async {
        let id = game
        do {
            let json = try await firstJSON(remote.api, "launcher/servers", agent: remote.userAgent)
            guard id == game, let all = json as? JSON else { return }
            servers = all.list(id).map { Server(raw: $0) }.sorted { $0.online > $1.online }
            if selected == nil {
                selection = servers.first { $0.number == settings.lastServer }?.id ?? servers.first?.id
            }
        } catch {
            if servers.isEmpty { detail = "Не удалось загрузить список серверов: \(error.localizedDescription)" }
        }
    }

    private func loadNews() async {
        let id = game
        guard let json = try? await firstJSON(remote.api, "launcher/projects", agent: remote.userAgent),
              let projects = json as? [JSON], id == game else { return }
        let list = projects.first { $0.str("gameId") == id }?.list("news") ?? []
        news = list.enumerated().map { News(id: $0.offset, raw: $0.element) }
    }

    func loadMods() async {
        let id = game
        guard let json = try? await firstJSON(remote.modsAPI, "/\(id)", agent: remote.userAgent),
              let data = json as? JSON, id == game else { return }
        var seen = Set<Int>()
        mods = (data.list("topOfMonth") + data.list("mods")).map { Mod(raw: $0) }
            .filter { ($0.raw["visible"] as? NSNumber)?.boolValue != false && seen.insert($0.id).inserted }
    }

    // MARK: файлы игры

    var actionTitle: String {
        switch stage {
        case .checking, .downloading: return "Отмена"
        case .needInstall: return "Установить"
        case .needUpdate: return "Обновить"
        case .setup: return "Подождите"
        case .running: return "В игре"
        case .idle, .ready: return "Играть"
        }
    }

    func action() {
        switch stage {
        case .checking, .downloading: task?.cancel()
        case .needInstall: confirmInstall()
        case .needUpdate: download(then: nil)
        default: play()
        }
    }

    func check(full: Bool = false, repair: Bool = false, then: (() -> Void)? = nil) {
        guard !busy && stage != .running || stage == .checking else { return }
        task?.cancel()
        stage = .checking
        status = "Проверка файлов…"
        detail = ""
        progress = 0
        let id = game
        let updater = Updater(config: config, game: id, remote: remote)
        let installed = FileManager.default.fileExists(atPath: updater.root.appendingPathComponent("gta_sa.exe").path)
        task = Task {
            do {
                let (manifest, cdn) = try await updater.manifest()
                let items = try await Task.detached { [weak self] in
                    try updater.plan(manifest, full: full, repair: repair) { done, total in
                        Task { @MainActor in
                            guard let self, self.stage == .checking else { return }
                            self.progress = Double(done) / Double(total)
                            self.status = "Проверка файлов… \(done) из \(total)"
                        }
                    }
                }.cancellable()
                try Task.checkCancellation()
                pending = items
                base = cdn
                let size = byteText(items.reduce(0) { $0 + $1.size })
                if items.isEmpty {
                    finishReady()
                    then?()
                } else if !installed {
                    stage = .needInstall
                    status = "Игра не установлена"
                    detail = "Нужно скачать \(size) в \(updater.root.path)"
                } else {
                    stage = .needUpdate
                    status = "Требуется обновить"
                    detail = "\(items.count) файлов, \(size)"
                    if then != nil { download(then: then) }
                }
            } catch is CancellationError {
                if id == game { cancelled() }
            } catch {
                fail("Ошибка", error)
            }
        }
    }

    private func download(then: (() -> Void)?) {
        stage = .downloading
        status = "Загрузка файлов…"
        progress = 0
        let updater = Updater(config: config, game: game, remote: remote)
        let items = pending, cdn = base, threads = config.threads
        let total = max(items.reduce(0) { $0 + $1.size }, 1)
        task = Task {
            do {
                try await updater.download(items, base: cdn, threads: threads) { done in
                    Task { @MainActor in
                        guard self.stage == .downloading else { return }
                        self.progress = Double(done) / Double(total)
                        self.status = "Загрузка: \(byteText(done)) из \(byteText(total))"
                    }
                }
                pending = []
                finishReady()
                then?()
            } catch {
                if Task.isCancelled { cancelled() } else { fail("Ошибка", error) }
            }
        }
    }

    private func finishReady() {
        stage = .ready
        status = "Готово к игре"
        detail = remote.notice
        progress = 1
    }

    private func cancelled() {
        stage = .needUpdate
        status = "Отменено"
        detail = "Нажмите «Обновить», чтобы продолжить."
        if pending.isEmpty { stage = .idle }
    }

    private func fail(_ title: String, _ error: Error) {
        stage = .idle
        status = title
        detail = error.localizedDescription
        alert(error.localizedDescription)
    }

    private func alert(_ text: String) {
        let box = NSAlert()
        box.messageText = text
        box.runModal()
    }

    private func ask(_ text: String, ok: String) -> Bool {
        let box = NSAlert()
        box.messageText = text
        box.addButton(withTitle: ok)
        box.addButton(withTitle: "Отмена")
        return box.runModal() == .alertFirstButtonReturn
    }

    private func confirmInstall() {
        let size = byteText(pending.reduce(0) { $0 + $1.size })
        if ask("Будет скачано \(size) в папку \(config.directory(game).path)", ok: "Скачать") { download(then: nil) }
    }

    func repair() {
        guard !busy, stage != .running else { return }
        if ask("Проверить все файлы, повреждённые скачать заново, лишние удалить? Настройки, моды и голосовой чат сохранятся.",
               ok: "Починить") {
            check(full: true, repair: true, then: {})
        }
    }

    // MARK: игра

    func play() {
        guard !busy, stage != .running else { return }
        guard let server = selected else { return alert("Выберите сервер в списке.") }
        let nick = settings.nick
        guard nick.range(of: "^[A-Za-z0-9_]{3,20}$", options: .regularExpression) != nil else {
            return alert("Введите ник: 3–20 символов, латиница, цифры и «_».")
        }
        do { _ = try runner.wine() } catch { return alert(error.localizedDescription) }
        if !runner.componentsReady {
            if ask("Перед первым запуском нужно подготовить Wine. Начать?", ok: "Начать") {
                setup { self.play() }
            }
            return
        }
        settings.lastServer = server.number
        check(repair: settings.options["autoClean"] == true) { self.launch(server) }
    }

    func setup(then: (() -> Void)? = nil) {
        guard !busy, stage != .running else { return }
        stage = .setup
        status = "Настройка Wine…"
        let runner = runner
        task = Task {
            do {
                let full = try await Task.detached {
                    try runner.setup { text in Task { @MainActor in self.detail = text } }
                }.value
                stage = .idle
                status = "Wine настроен"
                detail = ""
                if !full {
                    alert("Окружение создано без дополнительных компонентов. Если игра не запустится, "
                          + "установите winetricks (brew install winetricks) и повторите настройку.")
                }
                then?()
            } catch {
                fail("Ошибка настройки Wine", error)
            }
        }
    }

    private func launch(_ server: Server) {
        Task {
            let cdn = await cdnIndexes()
            let s = settings
            let options = s.options
            var host = server.raw.str("ip")
            if !resolves(host), let other = (server.raw["additionalIps"] as? [String])?.first(where: { $0 != host }) {
                host = other
            }
            var args = ["-c", "-h", host, "-p", server.raw.str("port"), "-n", s.nick, "-mem", String(s.memory), "-window"]
            if options["windowed"] != true { args.append("-modern_scale") }
            let flags: [(String, Bool)] = [
                ("-x", options["autoLogin"] == true),
                ("-widescreen", options["wideScreen"] == true),
                ("-ldo", options["preload"] == true),
                ("-trees_new", options["newGraphics"] == true || (options["graphics"] == true && game == "rodina")),
                ("-t", options["shitPc"] == true),
                ("-auth_cef_enable", options["authCef"] == true),
                ("-enable_grass", options["grass"] == true),
                ("-16bpp", options["oldResolution"] == true),
                ("-allow_hdr", options["hdrResolution"] == true),
            ]
            args += flags.filter { $0.1 }.map { $0.0 }
            if options["testBranch"] == true && !s.password.isEmpty { args += ["-z", s.password] }
            let fingerprint = machineFingerprint()
            args.append(definition.flag)
            args += remote.extraArgs[game] ?? []
            args += ["-userId", fingerprint]
            args += s.mods.values.map { $0.flag }.filter { !$0.isEmpty }
            args += ["-cdn", cdn.map(String.init).joined(separator: ",")]

            let root = config.directory(game)
            let exe = ["enb.exe", "gta-sa.exe", "gtasa.exe", "gta_sa.exe"].map { root.appendingPathComponent($0) }
                .first { FileManager.default.fileExists(atPath: $0.path) } ?? root.appendingPathComponent("gta_sa.exe")
            do {
                let runner = runner
                _ = try runner.launch(exe: exe, arguments: args, hidden: [fingerprint, s.password])
                stage = .running
                status = "Игра запущена — \(server.name)"
                if config.minimizeOnPlay { NSApp.hide(nil) }
                let wineserver = try runner.server()
                try await Task.sleep(nanoseconds: 3_000_000_000)
                let wait = try runner.start(wineserver, ["-w"])
                await Task.detached { wait.waitUntilExit() }.value
                finishReady()
                NSApp.unhide(nil)
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                fail("Не удалось запустить игру", error)
            }
        }
    }

    private func resolves(_ host: String) -> Bool {
        var result: UnsafeMutablePointer<addrinfo>?
        let ok = getaddrinfo(host, nil, nil, &result) == 0
        if ok { freeaddrinfo(result) }
        return ok
    }

    private func cdnIndexes() async -> [Int] {
        var result: [Int] = []
        for group in remote.pingGroups {
            var index = 0
            for (i, url) in group.enumerated() {
                if let data = try? await httpData(url + "/ping.json", agent: remote.userAgent, timeout: 5),
                   let json = try? JSONSerialization.jsonObject(with: data) as? JSON,
                   json.str("hash") == "5aa4731d5d84e09e2f7e7141e560104f" {
                    index = i
                    break
                }
            }
            result.append(index)
        }
        return result
    }

    // MARK: папка и моды

    func chooseDirectory() {
        guard !busy, stage != .running else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            settings.directory = url.path
            check()
        }
    }

    func install(_ mod: Mod) {
        let id = game
        let root = config.directory(id)
        guard busyMod == nil, !busy, stage != .running else { return }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("gta_sa.exe").path) else {
            return alert("Сначала установите игру.")
        }
        busyMod = mod.id
        let bases = [definition.cdn["mods"] ?? "", definition.cdn["modsReserve"] ?? ""]
        let agent = remote.userAgent
        Task {
            defer { busyMod = nil }
            do {
                let tree = try await firstJSON(remote.modsAPI, "/\(id)/\(mod.id)", agent: agent) as? JSON ?? [:]
                var files: [String] = []
                func walk(_ node: JSON, _ parent: String) async throws {
                    for child in node.list("data") {
                        if child.str("type").isEmpty {
                            try await walk(child, parent)
                            continue
                        }
                        let name = child.str("name")
                        guard safeName(name) else { continue }
                        let rel = parent.isEmpty ? name : parent + "/" + name
                        let target = root.appendingPathComponent(rel)
                        if child.str("type") == "dir" || child["data"] is [Any] {
                            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                            try await walk(child, rel)
                            continue
                        }
                        var data: Data?
                        for base in bases where data == nil {
                            data = try? await httpData("\(base)/\(mod.id)/\(encodedPath(rel))", agent: agent, timeout: 60)
                        }
                        guard let data else { throw Failure("Не удалось скачать \(rel)") }
                        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                                withIntermediateDirectories: true)
                        try data.write(to: target)
                        let hash = child.str("hash")
                        if !hash.isEmpty, try md5(of: target) != hash { throw Failure("Контрольная сумма не совпала: \(rel)") }
                        files.append(rel)
                    }
                }
                try await walk(tree, "")
                var s = config.settings(id, remote)
                s.mods[String(mod.id)] = ModRecord(version: mod.version, flag: mod.raw.str("flag"), files: files)
                config.games[id] = s
                config.save()
            } catch {
                alert(error.localizedDescription)
            }
        }
    }

    func uninstall(_ mod: Mod) {
        guard !busy, stage != .running, let record = settings.mods[String(mod.id)] else { return }
        let root = config.directory(game)
        for rel in record.files where safeName(rel) {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(rel))
        }
        settings.mods[String(mod.id)] = nil
        check()  // вернуть заменённые модом файлы
    }
}

extension Task where Success == [Item], Failure == Error {
    /// Отмена внешней задачи отменяет и проверку в фоне.
    func cancellable() async throws -> [Item] {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}
