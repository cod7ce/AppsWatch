import AppKit
import Foundation
import WatchUpdater

enum UpdateState: String, Decodable, Equatable {
    case ready
    case checking
    case available
    case current
    case error
    case disabled
    case unavailable
}

struct UpdateStatus: Decodable, Equatable {
    let state: UpdateState
    let message: String
    let version: String?
    let canCheck: Bool

    enum CodingKeys: String, CodingKey {
        case state
        case message
        case version
        case canCheck = "can_check"
    }

    static let unavailable = UpdateStatus(
        state: .unavailable,
        message: "更新服务不可用。",
        version: nil,
        canCheck: false
    )
}

@MainActor
final class AppUpdater: ObservableObject {
    static let releasesURL = URL(string: "https://github.com/cod7ce/AppsWatch/releases")!
    private static weak var sharedInstance: AppUpdater?

    @Published private(set) var status: UpdateStatus = .unavailable

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    var title: String {
        switch status.state {
        case .ready: return "可检查更新"
        case .checking: return "正在检查更新…"
        case .available: return "发现新版本"
        case .current: return "已是最新版本"
        case .disabled: return "测试实例中已停用更新"
        case .unavailable: return "当前运行方式不支持应用内更新"
        case .error: return "更新尚未完成"
        }
    }

    var detail: String {
        switch status.state {
        case .available:
            if let version = status.version, !version.isEmpty {
                return "可用版本 \(version)"
            }
            return ""
        case .disabled:
            return "请在正常启动的应用中检查和安装更新。"
        case .unavailable:
            return "请从发布与下载页面获取完整应用包。"
        case .error:
            return status.message
        default:
            return ""
        }
    }

    init(enabled: Bool = true) {
        Self.sharedInstance = self
        let env = ProcessInfo.processInfo.environment
        let allowUpdates = enabled
            && env["APPSWATCH_DISABLE_UPDATES"] == nil
            && env["APPSWATCH_HOME"] == nil
        aw_updater_initialize(allowUpdates, { cString in
            let json = String(cString: cString)
            Task { @MainActor in
                AppUpdater.sharedInstance?.apply(json: json)
            }
        })
        refreshStatus()
    }

    func checkForUpdates() {
        guard status.canCheck else { return }
        aw_updater_check()
        refreshStatus()
    }

    func refreshStatus() {
        let pointer = aw_updater_status()
        defer { free(pointer) }
        apply(json: String(cString: pointer))
    }

    private func apply(json: String) {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(UpdateStatus.self, from: data) else {
            status = UpdateStatus(
                state: .error,
                message: "无法解析更新状态。",
                version: nil,
                canCheck: false
            )
            return
        }
        if decoded != status {
            status = decoded
        }
    }
}
