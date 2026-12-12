import AppKit
import SwiftUI
import WatchCore

struct AddSheet: View {
    @ObservedObject var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var binary = ""
    @State private var arguments = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("添加托管项").font(.title2.bold()); Spacer(); Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain) }
            Text("选择应用或可执行文件。AppsWatch 会通过当前选择的 appwatch CLI 注册并启动。").font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text("显示名称").font(.caption.weight(.medium))
                TextField("例如：Safari", text: $name).textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("应用或可执行文件").font(.caption.weight(.medium))
                HStack { TextField("/Applications/App.app 或可执行文件路径", text: $binary).textFieldStyle(.roundedBorder); Button("选择…", action: pick) }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("启动参数（可选，每行一个参数）").font(.caption.weight(.medium))
                TextEditor(text: $arguments).font(.system(.body, design: .monospaced)).frame(height: 65).overlay(RoundedRectangle(cornerRadius: 7).stroke(.quaternary))
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("注册并启动") { save() }.keyboardShortcut(.defaultAction)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .onChange(of: binary) { _, value in if name.isEmpty, let app = Service.bundleURL(for: value) { name = app.deletingPathExtension().lastPathComponent } }
    }
    private func pick() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = true; panel.allowsMultipleSelection = false; panel.resolvesAliases = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            binary = url.path
            if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
        }
    }
    private func save() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines), cleanPath = binary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanPath.isEmpty else { error = "请填写名称并选择应用或可执行文件。"; return }
        let args = arguments.isEmpty ? [] : arguments.components(separatedBy: "\n")
        let url = URL(fileURLWithPath: (cleanPath as NSString).expandingTildeInPath)
        let executable = url.pathExtension.lowercased() == "app" ? Bundle(url: url)?.executableURL : url
        guard let executable else { error = "找不到应用主程序。"; return }
        model.perform("up", [cleanName, executable.path] + args)
        dismiss()
    }
}

struct ManagerView: View {
    @ObservedObject var model: WatchModel
    @ObservedObject var updater: AppUpdater
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) { Text("AppsWatch · ONES").font(.title3.bold()); Text("\(model.runningCount) 项正在托管 · 共 \(model.services.count) 项").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                TextField("搜索名称或路径", text: $model.search).textFieldStyle(.roundedBorder).frame(width: 200)
                Button { openWindow(id: "add") } label: { Label("添加", systemImage: "plus") }
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }.help("刷新状态")
            }.padding(16)
            Divider()
            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text("托管列表").font(.headline); Spacer(); Text("每 3 秒刷新").font(.caption2).foregroundStyle(.tertiary) }
                    if model.visible.isEmpty { ContentUnavailableView("没有托管项", systemImage: "square.stack.3d.up", description: Text("点击添加，注册应用或命令行程序。")) }
                    else { List(model.visible) { service in ServiceRow(service: service, model: model).listRowSeparator(.hidden) }.listStyle(.plain) }
                }.padding(12).frame(minWidth: 340)
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text("运行日志").font(.headline); Spacer(); if model.selected != nil { Button("在访达中显示") { showLog() } } }
                    if let entry = model.services.first(where: { $0.name == model.selected }) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.name).font(.headline)
                            Text(([entry.binary] + entry.arguments).joined(separator: "\n")).textSelection(.enabled)
                            Text("托管 PID：\(entry.supervisor.map(String.init) ?? "—")   应用 PID：\(entry.processes.isEmpty ? "—" : entry.processes.map(String.init).joined(separator: ", "))")
                            if entry.stopped { Text("已请求停止托管") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    ScrollView { Text(model.logText.isEmpty ? "选择一个应用查看日志" : model.logText).font(.system(.caption2, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                        .background(.background, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                }.padding(12).frame(minWidth: 240)
            }
            Divider()
            HStack(spacing: 12) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text("托管中的程序关闭后会自动重新启动；“关闭”会停止托管并退出应用。")
                Spacer()
                Text("v\(updater.currentVersion)").foregroundStyle(.tertiary)
                Button("检查更新") { updater.checkForUpdates() }
                    .disabled(!updater.status.canCheck)
                SettingsLink { Text("设置…") }
            }.font(.caption).padding(.horizontal, 14).padding(.vertical, 10)
        }
        .overlay(alignment: .bottom) { if let error = model.loadError { Text(error).foregroundStyle(.red).padding() } }
        .task { await model.poll() }
    }
    private func showLog() { if let path = model.services.first(where: { $0.name == model.selected })?.log { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
}

struct SettingsView: View {
    @ObservedObject var model: WatchModel
    @ObservedObject var updater: AppUpdater
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("CLI 设置").font(.title3.bold())
                Text("所有操作都调用当前选择的 appwatch CLI，与终端使用相同的启动和关闭逻辑。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("CLI 路径").foregroundStyle(.secondary)
                    Text(model.cliURL.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                    Spacer()
                    Button("选择…") { model.chooseCLI() }
                }
                Button("在访达中打开 appwatch 配置") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/appwatch")) }
                Text("自动检测优先使用 ~/.local/bin/appwatch；如终端使用其他版本，请在这里选择与终端完全相同的可执行文件。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                Text("版本与更新").font(.title3.bold())
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AppsWatch · ONES").font(.headline)
                        Text("版本 \(updater.currentVersion)").font(.callout).foregroundStyle(.secondary)
                        Text("macOS 原生应用托管与保活工具").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 4) {
                    Text(updater.title).font(.subheadline.weight(.medium))
                    if !updater.detail.isEmpty {
                        Text(updater.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 10) {
                    Button("检查更新") { updater.checkForUpdates() }
                        .disabled(!updater.status.canCheck)
                    Button("发布与下载") { NSWorkspace.shared.open(AppUpdater.releasesURL) }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("通过 Sparkle 手动检查更新并验证更新包签名。自动检查与后台下载默认关闭。")
                    Text("安装更新会重启 AppsWatch · ONES，已托管的应用会继续在后台运行。")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
