import AppKit
import SwiftUI
import WatchCore

@main
struct AppsWatchApp: App {
    @StateObject private var model = WatchModel()
    @StateObject private var updater = AppUpdater()
    var body: some Scene {
        MenuBarExtra("AppsWatch · ONES", systemImage: "macwindow.on.rectangle") {
            MenuContent(model: model, updater: updater)
                .frame(width: 380, height: 540)
                .background(Color(nsColor: .controlBackgroundColor).ignoresSafeArea())
        }
        .menuBarExtraStyle(.window)
        Window("AppsWatch · ONES", id: "manager") {
            ManagerView(model: model, updater: updater).frame(minWidth: 690, minHeight: 500)
        }.defaultSize(width: 830, height: 600)
        Window("添加托管项", id: "add") {
            AddSheet(model: model).frame(width: 440).padding(24)
        }.windowResizability(.contentSize)
        Settings { SettingsView(model: model, updater: updater).frame(width: 480).padding(24) }
    }
}

@MainActor final class WatchModel: ObservableObject {
    @Published var services: [Service] = []
    @Published var busy = false
    @Published var loadError: String?
    @Published var search = ""
    @Published var selected: String?
    @Published var logText = ""
    @Published var cliURL: URL
    private var refreshing = false
    private let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/appwatch")
    var runningCount: Int { services.filter { $0.supervisor != nil }.count }
    var visible: [Service] {
        services.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.binary.localizedCaseInsensitiveContains(search) }
    }
    init() {
        let fm = FileManager.default
        let candidates = [UserDefaults.standard.string(forKey: "appwatchCLI")].compactMap { $0 } + [
            fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/appwatch").path,
            "/opt/homebrew/bin/appwatch", "/usr/local/bin/appwatch",
            Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("appwatch").path
        ] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/appwatch" }
        cliURL = candidates.map { URL(fileURLWithPath: $0) }.first { fm.isExecutableFile(atPath: $0.path) } ?? URL(fileURLWithPath: candidates[0])
    }
    func chooseCLI() {
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.directoryURL = cliURL.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url, FileManager.default.isExecutableFile(atPath: url.path) {
            cliURL = url; UserDefaults.standard.set(url.path, forKey: "appwatchCLI")
            Task { await refresh() }
        }
    }
    func execute(_ args: [String]) async throws -> Data {
        let path = cliURL.path
        return try await Task.detached(priority: .userInitiated) { try Command.checked(path, args) }.value
    }
    func refresh() async {
        guard !refreshing else { return }; refreshing = true
        defer { refreshing = false }
        guard FileManager.default.isExecutableFile(atPath: cliURL.path) else { loadError = "找不到可执行的 appwatch 命令。请在设置中选择终端正在使用的 appwatch 文件。"; services = []; return }
        do {
            _ = try await execute(["list"])
            let files = (try? FileManager.default.contentsOfDirectory(at: config, includingPropertiesForKeys: nil)) ?? []
            let names = files.filter { $0.pathExtension == "argv" && !$0.lastPathComponent.hasPrefix(".") }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
            var loaded: [Service] = []
            for name in names {
                let argvURL = config.appendingPathComponent(name + ".argv")
                guard let contents = try? String(contentsOf: argvURL, encoding: .utf8) else { continue }
                var args = contents.components(separatedBy: "\n"); if args.last == "" { args.removeLast() }
                guard let binary = args.first, !binary.isEmpty,
                      let status = try? String(decoding: await execute(["status", name]), as: UTF8.self) else { continue }
                let fields = Dictionary(uniqueKeysWithValues: status.split(separator: "\n").compactMap { line -> (String, String)? in
                    guard let colon = line.firstIndex(of: ":") else { return nil }
                    return (line[..<colon].trimmingCharacters(in: .whitespaces), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
                })
                let supervisorText = fields["supervisor"] ?? "stopped"
                let supervisor = supervisorText.contains("running") ? Int32(supervisorText.filter(\.isNumber)) : nil
                let appText = fields["app"] ?? "not running"
                let processIDs = appText == "not running" ? [] : appText.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
                let errorPath = config.appendingPathComponent(".apps-watch/\(name).error")
                let issue = try? String(contentsOf: errorPath, encoding: .utf8)
                loaded.append(Service(name: name, binary: binary, arguments: Array(args.dropFirst()), supervisor: supervisor, processes: processIDs, stopped: FileManager.default.fileExists(atPath: config.appendingPathComponent(name + ".stop").path), log: fields["log"] ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/appwatch/\(name).log").path, issue: issue))
            }
            services = loaded
            if let entry = services.first(where: { $0.name == selected }) { showLog(entry) }
            else { selected = nil; logText = "" }
            loadError = nil
        } catch { loadError = error.localizedDescription }
    }
    func poll() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }
    func perform(_ action: String, _ args: [String]) {
        guard !busy else { return }; busy = true
        Task {
            defer { busy = false }
            if ["start", "up", "restart"].contains(action), let name = args.first {
                try? FileManager.default.removeItem(at: config.appendingPathComponent(".apps-watch/\(name).error"))
            }
            do { _ = try await execute([action] + args) }
            catch { let alert = NSAlert(); alert.messageText = "操作未完成"; alert.informativeText = error.localizedDescription; alert.runModal() }
            await refresh()
        }
    }
    func showLog(_ service: Service) {
        selected = service.name
        guard let handle = FileHandle(forReadingAtPath: service.log) else { logText = "暂无日志"; return }
        defer { try? handle.close() }
        do {
            let end = try handle.seekToEnd()
            try handle.seek(toOffset: end > 12000 ? end - 12000 : 0)
            logText = String(decoding: try handle.readToEnd() ?? Data(), as: UTF8.self)
            if logText.isEmpty { logText = "暂无日志" }
        } catch { logText = error.localizedDescription }
    }
}

struct MenuContent: View {
    @ObservedObject var model: WatchModel
    @ObservedObject var updater: AppUpdater
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("AppsWatch · ONES").font(.headline)
                    Text("\(model.runningCount) 项正在托管").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button { openWindow(id: "add"); NSApp.activate(ignoringOtherApps: true) } label: { Image(systemName: "plus") }.help("添加应用")
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }.help("刷新")
            }.padding(14)
            Divider()
            if let error = model.loadError { Text(error).foregroundStyle(.red).padding() }
            if model.services.isEmpty {
                ContentUnavailableView("还没有托管项", systemImage: "square.stack.3d.up", description: Text("点 + 添加应用或可执行程序"))
            } else {
                List(model.services) { service in
                    ServiceRow(service: service, compact: true, model: model)
                        .listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10))
                }.listStyle(.plain)
            }
            Divider()
            HStack(spacing: 10) {
                Button("打开完整管理器") { openWindow(id: "manager"); NSApp.activate(ignoringOtherApps: true) }.buttonStyle(.plain)
                Spacer()
                Button { updater.checkForUpdates() } label: {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(updater.status.state == .available ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.plain)
                .disabled(!updater.status.canCheck)
                .help(updater.status.state == .available ? "发现新版本，点击检查更新" : "检查更新")
                SettingsLink { Image(systemName: "gearshape") }.help("设置与更新")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.buttonStyle(.plain).help("退出 AppsWatch")
            }.font(.caption).padding(12)
        }.task { await model.poll() }
    }
}

struct ServiceRow: View {
    let service: Service
    var compact = false
    @ObservedObject var model: WatchModel
    @State private var confirmRemoval = false
    private var active: Bool { service.supervisor != nil }
    private var status: String {
        if active { return service.processes.isEmpty ? "托管中 · 等待启动" : "托管中 · 运行中" }
        return service.processes.isEmpty ? "已停止" : "运行中 · 未托管"
    }
    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: service.bundleURL?.path ?? service.binary)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(service.name).fontWeight(.semibold).lineLimit(1)
                HStack(spacing: 5) {
                    Circle().fill(active ? Color.green : Color.secondary).frame(width: 6, height: 6)
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                if let issue = service.issue { Text(issue).font(.caption).foregroundStyle(.orange).lineLimit(2).help(issue) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button { model.perform(active ? "down" : "start", [service.name]) } label: {
                Image(systemName: active ? "stop.fill" : "play.fill")
            }.help(active ? "关闭并停止托管" : "启动并托管")
            Menu {
                Button("查看详情与日志") { detail() }
                Button("重启并托管") { model.perform("restart", [service.name]) }
                if !active && !service.processes.isEmpty { Button("关闭应用") { model.perform("down", [service.name]) } }
                Divider()
                Button("移除…", role: .destructive) { confirmRemoval = true }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
        }
        .padding(8).background(model.selected == service.name && !compact ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle()).onTapGesture { if !compact { model.showLog(service) } }.buttonStyle(.borderless).disabled(model.busy)
        .confirmationDialog("关闭并移除 \(service.name)？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) { model.perform("remove", [service.name]) }
        } message: { Text("将删除保存的启动配置，保留运行日志。") }
    }
    @Environment(\.openWindow) private var openWindow
    private func detail() {
        model.showLog(service)
        if compact { openWindow(id: "manager"); NSApp.activate(ignoringOtherApps: true) }
    }
}
