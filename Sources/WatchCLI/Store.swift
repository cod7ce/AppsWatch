import AppKit
import CryptoKit
import Darwin
import Foundation
import WatchCore

let fm = FileManager.default
let home = ProcessInfo.processInfo.environment["APPSWATCH_HOME"].map { URL(fileURLWithPath: $0) } ?? fm.homeDirectoryForCurrentUser
let config = home.appendingPathComponent(".config/appwatch")
let logs = home.appendingPathComponent("Library/Logs/appwatch")
let internalDir = config.appendingPathComponent(".apps-watch")
let cli = Bundle.main.executableURL!.resolvingSymlinksInPath().standardizedFileURL
func path(_ name: String, _ suffix: String) -> URL { config.appendingPathComponent(name + suffix) }
func errorFile(_ name: String) -> URL { internalDir.appendingPathComponent(name + ".error") }
func logFile(_ name: String) -> URL { logs.appendingPathComponent(name + ".log") }
func job(_ name: String) -> String {
    "local.oens.appswatch." + SHA256.hash(data: Data((home.path + "/" + name).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
}
func validate(_ name: String) throws {
    guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), name.utf8.count <= 220,
          name.rangeOfCharacter(from: .controlCharacters) == nil else { throw WatchError("无效的服务名称：\(name)") }
}
func prepare() throws {
    for dir in [config, internalDir, logs] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
}
func locked(_ action: () throws -> Void) throws {
    try prepare()
    let fd = Darwin.open(internalDir.appendingPathComponent("lock").path, O_RDWR | O_CREAT, 0o600)
    guard fd >= 0 else { throw WatchError("无法打开配置锁") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw WatchError("无法锁定配置") }
    try action()
}
func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
func names() throws -> [String] {
    if !fm.fileExists(atPath: config.path) { return [] }
    return try fm.contentsOfDirectory(atPath: config.path).filter { !$0.hasPrefix(".") && $0.hasSuffix(".argv") }.map { String($0.dropLast(5)) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}
func argv(_ name: String) throws -> [String] {
    try validate(name)
    guard let source = read(path(name, ".argv")) else { throw WatchError("无法读取服务配置：\(name)") }
    var fields = source.components(separatedBy: "\n")
    if fields.last == "" { fields.removeLast() }
    guard fields.first?.isEmpty == false else { throw WatchError("服务配置为空：\(name)") }
    return fields
}
func validateArgs(_ args: [String]) throws {
    guard let first = args.first, first.hasPrefix("/"), fm.isExecutableFile(atPath: first),
          (try? URL(fileURLWithPath: first).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw WatchError("请选择可用的应用或可执行文件") }
    guard !args.contains(where: { $0.contains("\n") || $0.contains("\r") || $0.contains("\0") }) else { throw WatchError("单个参数不能包含换行或 NUL") }
    let real = URL(fileURLWithPath: first).resolvingSymlinksInPath()
    if let app = Service.bundleURL(for: real.path), Bundle(url: app)?.executableURL?.resolvingSymlinksInPath() != real { throw WatchError("请选择应用的主程序：\(app.lastPathComponent)") }
}
func save(_ name: String, _ args: [String]) throws {
    try validate(name); try validateArgs(args)
    try (args.joined(separator: "\n") + "\n").write(to: path(name, ".argv"), atomically: true, encoding: .utf8)
}
func supervisor(_ name: String) -> Int32? {
    guard let text = read(path(name, ".pid")), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1,
          kill(pid, 0) == 0, let info = try? Command.checked("/bin/ps", ["-ww", "-p", String(pid), "-o", "command="]) else { return nil }
    let cmd = String(decoding: info, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard cmd.hasSuffix("/appwatch __watch " + name) || cmd.contains("/appwatch __supervise " + name + " ") else { return nil }
    return pid
}
func processMap() -> [String: [Int32]] {
    let capacity = Int(proc_listallpids(nil, 0)) + 256
    var ids = [Int32](repeating: 0, count: capacity)
    let count = ids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
    var map: [String: [Int32]] = [:], buffer = [CChar](repeating: 0, count: 4096)
    for pid in ids.prefix(max(0, Int(count))) where pid > 1 {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) > 0,
              info.pbi_uid == getuid(), proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
        map[String(cString: buffer), default: []].append(pid)
    }
    return map
}
func processes(_ binary: String, _ map: [String: [Int32]]) -> [Int32] {
    guard !binary.isEmpty else { return [] }
    if let exact = map[binary] { return exact }
    guard let resolved = realpath(binary, nil) else { return [] }
    defer { free(resolved) }
    return map[String(cString: resolved)] ?? []
}
func service(_ name: String, _ map: [String: [Int32]]) -> Service {
    let args = (try? argv(name)) ?? [], binary = args.first ?? ""
    return Service(name: name, binary: binary, arguments: Array(args.dropFirst()), supervisor: supervisor(name), processes: processes(binary, map), stopped: fm.fileExists(atPath: path(name, ".stop").path), log: logFile(name).path, issue: args.isEmpty ? "配置无法读取" : read(errorFile(name)))
}
