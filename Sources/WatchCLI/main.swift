import Foundation
import WatchCore

let usage = """
AppsWatch · ONES
  appwatch list | status <name>
  appwatch add <name> <binary> [args...]     添加到列表
  appwatch up <name> <binary> [args...]      注册并启动托管
  appwatch start <name> [binary [args...]]  启动托管
  appwatch down|stop <name>                 停止托管并关闭应用
  appwatch restart <name> | remove <name>
  appwatch install-cli [--prefix <dir>]     安装到 <dir>/bin，默认 /usr/local/bin
"""
func install(_ args: [String]) throws {
    guard args.isEmpty || (args.count == 2 && args[0] == "--prefix" && args[1].hasPrefix("/")) else { throw WatchError(usage) }
    let folder = URL(fileURLWithPath: args.last ?? "/usr/local").appendingPathComponent("bin")
    let target = folder.appendingPathComponent("appwatch")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    if fm.contentsEqual(atPath: target.path, andPath: cli.path) { print(target.path); return }
    guard !fm.fileExists(atPath: target.path) else { throw WatchError("目标已有其他版本，请先移走原文件：\(target.path)") }
    let staging = folder.appendingPathComponent(".appwatch-" + UUID().uuidString)
    defer { try? fm.removeItem(at: staging) }
    try fm.copyItem(at: cli, to: staging)
    try fm.moveItem(at: staging, to: target)
    print(target.path)
}
func run(_ args: [String]) throws {
    let sub = args.first ?? "help", rest = Array(args.dropFirst())
    switch sub {
    case "help", "-h", "--help": print(usage)
    case "install-cli": try install(rest)
    case "list", "snapshot":
        guard rest.isEmpty else { throw WatchError(usage) }
        let map = processMap(), entries = try names().map { service($0, map) }
        if sub == "snapshot" { FileHandle.standardOutput.write(try JSONEncoder().encode(entries)) }
        else if entries.isEmpty { print("(no appwatch services)") }
        else { for s in entries { print("\(s.name)\t\(s.supervisor == nil ? "stopped" : "supervised")  (app \(s.processes.isEmpty ? "down" : "up"))") } }
    default:
        guard let name = rest.first else { throw WatchError(usage) }; try validate(name)
        let supplied = Array(rest.dropFirst())
        switch sub {
        case "status":
            guard supplied.isEmpty else { throw WatchError(usage) }; _ = try argv(name)
            let s = service(name, processMap())
            print("name: \(name)\nsupervisor: \(s.supervisor.map { "running (pid \($0))" } ?? "stopped")\napp: \(s.processes.isEmpty ? "not running" : s.processes.map(String.init).joined(separator: " "))\nbinary: \(s.binary)\nstop flag: \(s.stopped ? "present" : "absent")\nlog: \(s.log)")
            if let issue = s.issue { print(issue) }
        case "__watch":
            do { try watch(name) } catch { try? error.localizedDescription.write(to: errorFile(name), atomically: true, encoding: .utf8); throw error }
        case "add", "up", "start":
            try locked {
                if sub == "add", fm.fileExists(atPath: path(name, ".argv").path) { throw WatchError("名称已存在：\(name)") }
                if sub != "start" || !supplied.isEmpty {
                    if supervisor(name) != nil, (try? argv(name)) != supplied { throw WatchError("请先关闭服务，再修改启动配置") }
                    try save(name, supplied)
                }
                if sub != "add" { try start(name) }
            }
        case "stop", "down", "remove", "restart":
            guard supplied.isEmpty else { throw WatchError(usage) }
            try locked {
                if sub == "remove" { try remove(name) }
                else { try down(name); if sub == "restart" { try start(name) } }
            }
        default: throw WatchError(usage)
        }
    }
}
do { try run(Array(CommandLine.arguments.dropFirst())) }
catch { FileHandle.standardError.write(Data(("appwatch: " + error.localizedDescription + "\n").utf8)); exit(1) }
