import Foundation

struct WineRunner {
    let config: Config

    static func find(_ names: [String]) -> String? {
        let apps = ["/Applications", NSHomeDirectory() + "/Applications"]
        var bundles = ["Stable", "Staging", "Devel"].map { "Wine \($0).app/Contents/Resources/wine/bin" }
        bundles.append("CrossOver.app/Contents/SharedSupport/CrossOver/bin")
        var dirs = apps.flatMap { app in bundles.map { "\(app)/\($0)" } }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin"]
        return dirs.flatMap { dir in names.map { "\(dir)/\($0)" } }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func wine() throws -> String {
        let found = config.wine.isEmpty ? Self.find(["wine", "wine64"]) : config.wine
        if let found, FileManager.default.isExecutableFile(atPath: found) { return found }
        throw Failure("Wine не найден. Перетащите Wine Devel или Wine Stable в «Программы» или укажите путь в настройках.")
    }

    func server() throws -> String {
        URL(fileURLWithPath: try wine()).resolvingSymlinksInPath()
            .deletingLastPathComponent().appendingPathComponent("wineserver").path
    }

    var componentsReady: Bool { FileManager.default.fileExists(atPath: config.prefix + "/.arizona-components") }

    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["WINEPREFIX"] = config.prefix
        env["WINEDEBUG"] = "-all,err+module"
        if env["WINEDLLOVERRIDES"] == nil { env["WINEDLLOVERRIDES"] = "mscoree,mshtml=" }
        // для winetricks: где искать Wine
        if let wine = try? wine(), let server = try? server() {
            env["WINE"] = wine
            env["WINESERVER"] = server
            env["PATH"] = URL(fileURLWithPath: wine).deletingLastPathComponent().path
                + ":/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        }
        return env
    }

    @discardableResult
    func start(_ executable: String, _ arguments: [String], in directory: URL? = nil, hidden: Set<String> = []) throws -> Process {
        let fm = FileManager.default
        try fm.createDirectory(at: Paths.data, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: Paths.log.path) { fm.createFile(atPath: Paths.log.path, contents: nil) }
        let log = try FileHandle(forWritingTo: Paths.log)
        try log.seekToEnd()
        let shown = arguments.map { hidden.contains($0) ? "<скрыто>" : $0 }.joined(separator: " ")
        log.write(Data("\n=== \(Date()) \(executable) \(shown)\n".utf8))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = log
        process.standardError = log
        process.currentDirectoryURL = directory
        try process.run()
        return process
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        let process = try start(executable, arguments)
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw Failure("Команда завершилась с ошибкой (подробности в \(Paths.log.path))")
        }
    }

    /// Создать префикс; компоненты ставятся, если есть winetricks. DXVK на macOS не ставится.
    func setup(step: (String) -> Void) throws -> Bool {
        try FileManager.default.createDirectory(atPath: config.prefix, withIntermediateDirectories: true)
        step("Создание окружения Wine…")
        try run(try wine(), ["wineboot", "-i"])
        try run(try server(), ["-w"])
        let winetricks = Self.find(["winetricks"])
        if let winetricks {
            for verb in ["win10", "corefonts", "vcrun2010", "vcrun2013", "vcrun2022", "d3dx9", "d3dcompiler_47"] {
                step("winetricks \(verb)…")
                try run(winetricks, ["-q", "--unattended", verb])
            }
        }
        FileManager.default.createFile(atPath: config.prefix + "/.arizona-components", contents: nil)
        return winetricks != nil
    }

    func winecfg() throws { try start(try wine(), ["winecfg"]) }

    func kill() throws { try start(try server(), ["-k"]) }

    /// Запустить игру и вернуть процесс, который завершится вместе с ней.
    func launch(exe: URL, arguments: [String], hidden: Set<String>) throws -> Process {
        try start(try wine(), [exe.path] + arguments, in: exe.deletingLastPathComponent(), hidden: hidden)
    }
}
