import AppKit
import Foundation
import WatchCore

private let domain = "gui/\(getuid())"
private func unload(_ name: String) throws {
    let target = domain + "/" + job(name)
    if try Command.run("/bin/launchctl", ["print", target]).0 == 0 {
        _ = try Command.checked("/bin/launchctl", ["bootout", target])
    }
}
func start(_ name: String) throws {
    let args = try argv(name)
    let alreadySupervised = supervisor(name) != nil
    if !alreadySupervised {
        try validateArgs(args)
        try unload(name)
        for file in [path(name, ".stop"), errorFile(name), path(name, ".pid")] where fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
        let label = job(name), plist = internalDir.appendingPathComponent(job(name) + ".plist")
        let spec: [String: Any] = ["Label": label, "ProgramArguments": [cli.path, "__watch", name], "RunAtLoad": true,
            "EnvironmentVariables": ["APPSWATCH_HOME": home.path], "StandardOutPath": logFile(name).path, "StandardErrorPath": logFile(name).path]
        try PropertyListSerialization.data(fromPropertyList: spec, format: .xml, options: 0).write(to: plist, options: .atomic)
        _ = try Command.checked("/bin/launchctl", ["bootstrap", domain, plist.path])
    }
    for _ in 0..<70 {
        if let message = read(errorFile(name)) { throw WatchError(message) }
        if supervisor(name) != nil && !processes(args[0], processMap()).isEmpty { return }
        Thread.sleep(forTimeInterval: 0.1)
    }
    let report = try? Command.checked("/bin/launchctl", ["print", domain + "/" + job(name)])
    let details = report.map { String(decoding: $0, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("last exit code =") || $0.hasPrefix("last terminating signal =") }.joined(separator: "，") } ?? ""
    let reason = details.isEmpty ? "未检测到目标应用进程" : details
    let message = "未能确认 \(name) 已启动（\(reason)）。日志：\(logFile(name).path)"
    if !alreadySupervised {
        try unload(name)
        try message.write(to: errorFile(name), atomically: true, encoding: .utf8)
    }
    throw WatchError(message)
}
func down(_ name: String) throws {
    let args = try argv(name), binary = args[0]
    try Data().write(to: path(name, ".stop"), options: .atomic)
    if let pid = supervisor(name) {
        kill(pid, SIGTERM)
        for _ in 0..<50 where supervisor(name) == pid { Thread.sleep(forTimeInterval: 0.1) }
        guard supervisor(name) != pid else { throw WatchError("托管程序仍在退出，请稍后重试") }
    }
    try unload(name)
    let ids = processes(binary, processMap())
    for pid in ids {
        if Service.bundleURL(for: binary) != nil, let app = NSRunningApplication(processIdentifier: pid) { _ = app.terminate() }
        else { kill(pid, SIGTERM) }
    }
    for _ in 0..<50 {
        if ids.allSatisfy({ kill($0, 0) != 0 }) { return }
        Thread.sleep(forTimeInterval: 0.1)
    }
    throw WatchError("托管已停止，应用仍在退出。请检查是否需要保存文件，然后重试。")
}
func remove(_ name: String) throws {
    try down(name)
    for file in [path(name, ".argv"), path(name, ".pid"), path(name, ".stop"), errorFile(name), internalDir.appendingPathComponent(job(name) + ".plist")] where fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
}
func watch(_ name: String) throws {
    guard getppid() == 1 else { throw WatchError("托管进程需要由当前用户的 launchd 服务启动") }
    let args = try argv(name)
    try validateArgs(args)
    let binary = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath()
    let app = Service.bundleURL(for: binary.path)
    let stop = path(name, ".stop"), pid = path(name, ".pid")
    func stopping() -> Bool { fm.fileExists(atPath: stop.path) }
    func ready() throws { try "\(getpid())\n".write(to: pid, atomically: true, encoding: .utf8) }
    defer { if read(pid) == "\(getpid())\n" { try? fm.removeItem(at: pid) } }
    var quickExits = 0
    while !stopping() {
        let began = Date()
        if !processes(binary.path, processMap()).isEmpty {
            try ready()
            while !stopping() && !processes(binary.path, processMap()).isEmpty { Thread.sleep(forTimeInterval: 2) }
        } else if let app {
            // `open -W` waits on LaunchServices' process handle, not necessarily the
            // registered binary. Submit one normal open, then observe the actual app.
            let (code, output) = try Command.run("/usr/bin/open", ["-a", app.path] + (args.count > 1 ? ["--args"] + Array(args.dropFirst()) : []))
            guard code == 0 else { throw WatchError("macOS 未能打开 \(name)：\(String(decoding: output, as: UTF8.self))") }
            for _ in 0..<45 {
                if stopping() { return }
                if !processes(args[0], processMap()).isEmpty { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            guard !processes(args[0], processMap()).isEmpty else {
                throw WatchError("系统已收到打开 \(name) 的请求，但未检测到目标进程。请检查应用是否能从访达打开，以及系统或设备管理日志。")
            }
            try ready()
            while !stopping() && !processes(args[0], processMap()).isEmpty { Thread.sleep(forTimeInterval: 0.5) }
        } else {
            let child = Process(); child.executableURL = binary; child.arguments = Array(args.dropFirst())
            try child.run()
            Thread.sleep(forTimeInterval: 0.25)
            if child.isRunning { try ready() }
            child.waitUntilExit()
            if stopping() { return }
        }
        if stopping() { return }
        quickExits = Date().timeIntervalSince(began) < 5 ? quickExits + 1 : 0
        if quickExits >= 3 { throw WatchError("程序连续三次在 5 秒内退出，托管已暂停。日志：\(logFile(name).path)") }
        Thread.sleep(forTimeInterval: Double(max(1, quickExits)))
    }
}
