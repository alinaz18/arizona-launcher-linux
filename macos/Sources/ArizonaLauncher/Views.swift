import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: Model
    private let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $model.config.game) {
                    ForEach(["arizona", "rodina", "village"], id: \.self) { id in
                        Text(model.remote.games[id]?.title ?? id).tag(id)
                    }
                }
                .labelsHidden().fixedSize().disabled(model.busy || model.stage == .running)
                Spacer()
                Text("Ник:")
                TextField("Nick_Name", text: nick).textFieldStyle(.roundedBorder).frame(width: 220)
            }
            .padding(12)
            TabView {
                ServersView().tabItem { Text("Серверы") }
                NewsView().tabItem { Text("Новости") }
                ModsView().tabItem { Text("Моды") }
                GameSettingsView().tabItem { Text("Настройки игры") }
            }
            .padding(.horizontal, 12)
            BottomBar()
        }
        .onChange(of: model.config.game) { _ in Task { await model.gameChanged() } }
        .onReceive(timer) { _ in Task { await model.loadServers() } }
    }

    private var nick: Binding<String> {
        Binding(get: { model.settings.nick }, set: { value in
            let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")
            model.settings.nick = String(value.filter { allowed.contains($0) }.prefix(20))
        })
    }
}

struct BottomBar: View {
    @EnvironmentObject var model: Model

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.status).bold()
                ProgressView(value: min(max(model.progress, 0), 1))
                Text(model.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Menu("⋯") {
                Button("Проверить файлы") { model.check(full: true) }
                Button("Починить игру…") { model.repair() }
                Button("Настроить Wine") { model.setup() }
                Button("Открыть папку игры") { NSWorkspace.shared.open(model.config.directory(model.game)) }
                Button("Журнал Wine") { NSWorkspace.shared.open(Paths.log) }
            }
            .fixedSize()
            Button { model.action() } label: {
                Text(model.actionTitle).font(.title3.bold()).frame(width: 150, height: 32)
            }
            .buttonStyle(.borderedProminent).tint(.orange)
            .disabled(model.stage == .setup || model.stage == .running)
        }
        .padding(14)
    }
}

struct ServersView: View {
    @EnvironmentObject var model: Model
    @State private var search = ""

    private var visible: [Server] {
        model.servers.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        HSplitView {
            VStack {
                HStack {
                    TextField("Поиск сервера…", text: $search).textFieldStyle(.roundedBorder)
                    Button("Обновить") { Task { await model.loadServers() } }
                }
                Table(visible, selection: $model.selection) {
                    TableColumn("Сервер") { s in Text((s.recommended ? "★ " : "") + s.name) }
                    TableColumn("№") { Text("\($0.number)") }.width(40)
                    TableColumn("Онлайн") { Text("\($0.online) / \($0.maxPlayers)") }.width(100)
                    TableColumn("Очередь") { Text($0.queue > 0 ? "\($0.queue)" : "—") }.width(70)
                    TableColumn("Бонусы") { Text($0.bonus) }.width(140)
                }
            }
            .padding(8)
            VStack(alignment: .leading, spacing: 8) {
                if let s = model.selected {
                    Text(s.name).font(.title2.bold())
                    Text(s.address).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("Онлайн: \(s.online) из \(s.maxPlayers)")
                    if s.queue > 0 { Text("Очередь: \(s.queue)") }
                    if !s.bonus.isEmpty { Text(s.bonus) }
                    HStack {
                        ForEach(["tg", "vk"], id: \.self) { key in
                            if let url = URL(string: s.raw.str(key)), !s.raw.str(key).isEmpty {
                                Link(key == "tg" ? "Telegram" : "VK", destination: url)
                            }
                        }
                    }
                } else {
                    Text("Выберите сервер").font(.title2)
                }
                Spacer()
            }
            .padding(12).frame(minWidth: 260, maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct NewsView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                ForEach(model.definition.links, id: \.0) { link in
                    Link(link.0, destination: URL(string: link.1)!)
                }
            }
            List(model.news) { item in
                HStack(alignment: .top, spacing: 12) {
                    AsyncImage(url: URL(string: item.raw.str("imageUrl"))) { $0.resizable().scaledToFill() }
                        placeholder: { Color.gray.opacity(0.2) }
                        .frame(width: 160, height: 90).clipped().cornerRadius(6)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.raw.str("title")).bold()
                        Text(item.raw.str("date")).font(.caption).foregroundStyle(.secondary)
                        Text(item.raw.str("description"))
                        if let url = URL(string: item.raw.str("url")), !item.raw.str("url").isEmpty {
                            Link("Открыть", destination: url)
                        }
                    }
                }
            }
        }
        .padding(8)
    }
}

struct ModsView: View {
    @EnvironmentObject var model: Model
    @State private var search = ""
    @State private var onlyInstalled = false

    private var visible: [Mod] {
        model.mods.filter { mod in
            (search.isEmpty || (mod.title + " " + mod.raw.str("author")).localizedCaseInsensitiveContains(search))
                && (!onlyInstalled || model.settings.mods[String(mod.id)] != nil)
        }
    }

    var body: some View {
        VStack {
            HStack {
                TextField("Поиск мода…", text: $search).textFieldStyle(.roundedBorder)
                Toggle("Установленные", isOn: $onlyInstalled)
                Button("Обновить") { Task { await model.loadMods() } }
            }
            List(visible) { mod in
                let installed = model.settings.mods[String(mod.id)]
                HStack(spacing: 12) {
                    AsyncImage(url: URL(string: mod.raw.str("image"))) { $0.resizable().scaledToFill() }
                        placeholder: { Color.gray.opacity(0.2) }
                        .frame(width: 48, height: 48).clipped().cornerRadius(8)
                    VStack(alignment: .leading) {
                        Text(mod.title).bold()
                        Text(mod.raw.str("shortDescription")).lineLimit(2)
                        Text("\(mod.raw.str("author")) · \(mod.version)").font(.caption).foregroundStyle(.secondary)
                    }
                    .help(mod.raw.str("description"))
                    Spacer()
                    if model.busyMod == mod.id {
                        ProgressView().controlSize(.small)
                    } else if let installed {
                        if installed.version != mod.version { Button("Обновить") { model.install(mod) } }
                        Button("Удалить") { model.uninstall(mod) }
                    } else {
                        Button("Установить") { model.install(mod) }
                    }
                }
            }
        }
        .padding(8)
    }
}

struct GameSettingsView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Память для игры:", selection: Binding(get: { model.settings.memory },
                                                            set: { model.settings.memory = $0 })) {
                    ForEach([1024, 2048, 3072, 4096], id: \.self) { Text("\($0) МБ").tag($0) }
                }
                .frame(width: 320)
                HStack {
                    Text("Папка игры:")
                    Text(model.config.directory(model.game).path).textSelection(.enabled).lineLimit(1)
                    Button("Изменить…") { model.chooseDirectory() }
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                    ForEach(model.definition.options, id: \.id) { option in
                        VStack(alignment: .leading) {
                            Toggle(optionInfo[option.id]?.title ?? option.id, isOn: binding(option.id))
                            Text(optionInfo[option.id]?.help ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if model.settings.options["testBranch"] == true {
                    SecureField("Пароль тестовой ветки", text: Binding(get: { model.settings.password },
                                                                       set: { model.settings.password = $0 }))
                        .frame(width: 320)
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { model.settings.options[id] == true }, set: { value in
            model.settings.options[id] = value
            if id == "newGraphics" { model.check() }  // другой набор текстур
        })
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        Form {
            TextField("Папка для игр", text: $model.config.gamesRoot)
            TextField("Путь к Wine (пусто = найти)", text: $model.config.wine)
            TextField("Префикс Wine", text: $model.config.prefix)
            Stepper("Потоков загрузки: \(model.config.threads)", value: $model.config.threads, in: 1...16)
            Toggle("Скрывать лаунчер во время игры", isOn: $model.config.minimizeOnPlay)
            HStack {
                Button("Настроить Wine") { model.setup() }
                Button("winecfg") { try? model.runner.winecfg() }
                Button("Закрыть игру") { try? model.runner.kill() }
            }
            Text("Неофициальный лаунчер. Не связан с администрацией проекта.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20).frame(width: 600)
        .onDisappear { model.config.save() }
    }
}
