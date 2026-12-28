import SwiftUI

extension WorkLaunch {
    func statusText(_ en: Bool) -> String {
        switch status {
        case .running: return en ? "Running" : "执行中"
        case .succeeded: return en ? "Completed" : "已完成"
        case .cancelled: return en ? "Cancelled" : "已停止"
        case .failed:
            switch failure {
            case "draft_only": return en ? "Draft only · not started" : "仅生成草稿，未执行"
            case "needs_input": return en ? "Needs input" : "待补充信息"
            case "authorization": return en ? "Sign in required" : "请检查登录"
            case "content_restricted": return en ? "Request declined" : "请求未被接受"
            case "timeout": return en ? "Timed out" : "已超时"
            case "not_installed": return en ? "CLI missing" : "未安装 CLI"
            case "too_large": return en ? "Size limit exceeded" : "超出大小限制"
            default: return en ? "Failed" : "执行失败"
            }
        }
    }
    var icon: String {
        switch status {
        case .running: "clock"
        case .succeeded: "checkmark.circle.fill"
        case .cancelled: "stop.circle"
        case .failed: "exclamationmark.triangle"
        }
    }
    var color: Color {
        switch status {
        case .running: Aizuri.lake
        case .succeeded: Aizuri.jade
        case .cancelled: Aizuri.caption
        case .failed: Aizuri.warning
        }
    }
}
