import CryptoKit
import Foundation
import IOKit

typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func str(_ key: String) -> String {
        if let s = self[key] as? String { return s }
        if let n = self[key] as? NSNumber { return n.stringValue }
        return ""
    }
    func int(_ key: String) -> Int {
        if let n = self[key] as? NSNumber { return n.intValue }
        return Int(self[key] as? String ?? "") ?? 0
    }
    func bool(_ key: String) -> Bool { (self[key] as? NSNumber)?.boolValue ?? false }
    func list(_ key: String) -> [JSON] { self[key] as? [JSON] ?? [] }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct GameDefinition {
    let title: String
    let flag: String
    var cdn: [String: String]
    let options: [(id: String, on: Bool)]
    let links: [(String, String)]
}

struct Option {
    let title: String
    let help: String
}

let optionInfo: [String: Option] = [
    "wideScreen": Option(title: "Широкий экран", help: "Расширяет угол обзора и адаптирует интерфейс под современные мониторы."),
    "autoLogin": Option(title: "Автологин", help: "Сохраняет пароль и выполняет автоматический вход в аккаунт."),
    "shitPc": Option(title: "Слабый ПК", help: "Отключает эффекты и снижает качество текстур."),
    "oldResolution": Option(title: "Устаревшие разрешения", help: "Отключает 32-bit режим экрана."),
    "hdrResolution": Option(title: "Поддержка HDR", help: "[BETA] Возможны искажения цветов."),
    "grass": Option(title: "Дополнительная растительность", help: "Повышает детализацию травы. Может снизить FPS."),
    "newGraphics": Option(title: "Новые текстуры", help: "Меняет набор скачиваемых файлов."),
    "graphics": Option(title: "Улучшенная графика", help: "Освещение и небо. Снижает производительность."),
    "autoClean": Option(title: "Автоочистка", help: "Удаляет лишние файлы из папки игры перед запуском."),
    "preload": Option(title: "Предзагрузка", help: "Загружает модели заранее. Возможны подлагивания."),
    "windowed": Option(title: "Запуск в окне", help: "Игра запускается в окне."),
    "authCef": Option(title: "Новая авторизация", help: "Обновлённый вид входа в игру."),
    "testBranch": Option(title: "Тестовая ветка", help: "Нужен пароль тестов."),
]

/// Адреса и списки; могут обновляться из remote.json репозитория, как в Linux-версии.
struct Remote {
    var userAgent = "Arizona PC/0.0.144"
    var api = ["https://api.arizona-five.com/", "https://arz-api-reserve.s-amp.com/"]
    var modsAPI = ["https://api-samp.arizona-five.com/launcher/mods", "https://arz-api-samp-reserve.s-amp.com/launcher/mods"]
    var pingGroups = [
        ["https://cdn.azresources.cloud", "https://resources.azgames-cdn.ru"],
        ["https://cdn.azsounds.net", "https://azgamesound-cdn.ru"],
        ["https://server-api.arizona.games", "https://server-api.azgames-cdn.ru"],
    ]
    var extraArgs: [String: [String]] = [:]
    var notice = ""
    var games: [String: GameDefinition] = [
        "arizona": GameDefinition(
            title: "Arizona RP", flag: "-arizona",
            cdn: ["main": "https://pc.az-ins.com/release", "reserve": "https://arz-pc.react-group.tech/release",
                  "mods": "https://pc.az-ins.com/resource/mods", "modsReserve": "https://arz-pc.react-group.tech/resource/mods"],
            options: [("wideScreen", true), ("autoLogin", true), ("shitPc", false), ("oldResolution", false),
                      ("hdrResolution", false), ("grass", true), ("newGraphics", true), ("autoClean", false),
                      ("preload", false), ("windowed", false), ("authCef", true), ("testBranch", false)],
            links: [("Сайт", "https://arizona-rp.com"), ("Форум", "https://forum.arizona-rp.com"),
                    ("Помощь", "https://help.arizona-rp.com"), ("Магазин", "https://arizona-rp.com/shop"),
                    ("Telegram", "https://t.me/arizona_rpcom"), ("VK", "https://vk.com/arizonastaterp"),
                    ("Discord", "https://discord.gg/arizona-games")]),
        "rodina": GameDefinition(
            title: "Rodina RP", flag: "-rodina",
            cdn: ["main": "https://pc.rod-ins.com/release", "reserve": "https://rod-pc.react-group.tech/release",
                  "mods": "https://pc.rod-ins.com/resource/mods", "modsReserve": "https://rod-pc.react-group.tech/resource/mods"],
            options: [("wideScreen", true), ("autoLogin", true), ("shitPc", false), ("autoClean", false),
                      ("preload", false), ("windowed", false), ("graphics", false)],
            links: [("Сайт", "https://rodina-rp.com"), ("Форум", "https://forum.rodina-rp.com"),
                    ("Помощь", "https://help.rodina-rp.com"), ("Telegram", "https://t.me/rodina_com"),
                    ("VK", "https://vk.com/rodina_rp"), ("Discord", "https://discord.gg/rodinagames")]),
        "village": GameDefinition(
            title: "Жизнь в деревне", flag: "-village",
            cdn: ["main": "https://pc.az-ins.com/village", "reserve": "https://arz-pc.react-group.tech/village",
                  "mods": "https://pc.az-ins.com/village/mods", "modsReserve": "https://arz-pc.react-group.tech/village/mods"],
            options: [("wideScreen", true), ("autoLogin", true), ("shitPc", false), ("autoClean", false),
                      ("preload", false), ("windowed", false), ("graphics", false)],
            links: [("Сайт", "https://bone-country.ru"), ("Форум", "https://forum.bone-country.ru"),
                    ("Telegram", "https://t.me/arizona_rpcom"), ("VK", "https://vk.com/bone_country")]),
    ]

    mutating func apply(_ data: JSON) {
        guard data.int("schema") == 1 else { return }
        func https(_ v: Any?) -> [String]? {
            guard let a = v as? [String], !a.isEmpty, a.allSatisfy({ $0.hasPrefix("https://") }) else { return nil }
            return a
        }
        let agent = data.str("user_agent")
        if !agent.isEmpty && agent.count < 100 { userAgent = agent }
        api = https(data["api"]) ?? api
        modsAPI = https(data["mods_api"]) ?? modsAPI
        if let groups = data["ping_groups"] as? [[String]], groups.count == 3, groups.allSatisfy({ https($0) != nil }) {
            pingGroups = groups
        }
        for (id, value) in data["games"] as? JSON ?? [:] {
            guard games[id] != nil, let g = value as? JSON else { continue }
            for (key, url) in g["cdn"] as? [String: String] ?? [:] where url.hasPrefix("https://") {
                games[id]?.cdn[key] = url
            }
            if let extra = g["extra_args"] as? [String], extra.allSatisfy({ $0.hasPrefix("-") && !$0.contains(" ") }) {
                extraArgs[id] = extra
            }
        }
        notice = data.str("notice")
    }
}

struct ModRecord: Codable {
    var version: String
    var flag: String
    var files: [String]
}

struct GameSettings: Codable {
    var nick = ""
    var memory = 2048
    var password = ""
    var lastServer: Int?
    var options: [String: Bool] = [:]
    var mods: [String: ModRecord] = [:]
    var directory: String?
}

struct Config: Codable {
    var game = "arizona"
    var gamesRoot = NSHomeDirectory() + "/Games/arizona-launcher"
    var wine = ""  // пусто = найти автоматически
    var prefix = Paths.data.appendingPathComponent("prefix").path
    var threads = 4
    var minimizeOnPlay = true
    var games: [String: GameSettings] = [:]

    static func load() -> Config {
        guard let data = try? Data(contentsOf: Paths.config),
              let cfg = try? JSONDecoder().decode(Config.self, from: data) else { return Config() }
        return cfg
    }

    func save() {
        try? FileManager.default.createDirectory(at: Paths.data, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Paths.config, options: .atomic)
    }

    func settings(_ id: String, _ remote: Remote) -> GameSettings {
        var s = games[id] ?? GameSettings()
        for option in remote.games[id]?.options ?? [] where s.options[option.id] == nil {
            s.options[option.id] = option.on
        }
        return s
    }

    func directory(_ id: String) -> URL {
        URL(fileURLWithPath: games[id]?.directory ?? gamesRoot + "/" + id)
    }
}

enum Paths {
    static let data = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Arizona Launcher")
    static let config = data.appendingPathComponent("config.json")
    static let log = data.appendingPathComponent("wine.log")
}

func httpData(_ url: String, agent: String, timeout: TimeInterval = 15) async throws -> Data {
    guard let u = URL(string: url) else { throw Failure("Неверный адрес: \(url)") }
    var request = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    request.setValue(agent, forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("Ошибка HTTP для \(url)") }
    return data
}

/// Основной адрес, при ошибке — резервный.
func firstJSON(_ bases: [String], _ path: String, agent: String) async throws -> Any {
    var last: Error = Failure("Нет адресов")
    for base in bases {
        do {
            return try JSONSerialization.jsonObject(with: try await httpData(base + path, agent: agent))
        } catch {
            last = error
        }
    }
    throw last
}

func encodedPath(_ path: String) -> String {
    let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "#?;%"))
    return path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
        .joined(separator: "/")
}

/// Путь из манифеста не должен выходить за пределы папки игры.
func safeName(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix("/") && !name.split(separator: "/").contains("..")
}

func md5(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = Insecure.MD5()
    while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
        try Task.checkCancellation()
        hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func machineFingerprint() -> String {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    defer { IOObjectRelease(service) }
    let value = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)
    let id = value?.takeRetainedValue() as? String ?? Host.current().localizedName ?? "mac"
    return SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
}
