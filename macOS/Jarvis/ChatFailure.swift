import Foundation

/// Persist a category with the originating message, never stderr, prompts or credentials.
enum ChatFailure: String, Codable, Sendable {
    case notInstalled, launch, authorization, timeout, tooLarge, declined, noAnswer, failed
    init(_ error: Error) {
        switch error as? WorkIssue {
        case .notInstalled: self = .notInstalled
        case .launch: self = .launch
        case .authorization: self = .authorization
        case .timeout: self = .timeout
        case .tooLarge: self = .tooLarge
        case .contentRestricted: self = .declined
        case .noAnswer: self = .noAnswer
        default: self = .failed
        }
    }
    func message(_ en: Bool) -> String {
        switch self {
        case .authorization: return en ? "Check sign-in and permissions." : "请检查账号登录和访问权限。"
        case .launch: return en ? "The client could not start." : "客户端未能启动。"
        case .notInstalled: return en ? "Client not found." : "未找到所选客户端。"
        case .timeout: return en ? "The provider timed out." : "提供方响应超时。"
        case .tooLarge: return en ? "The request or response is too large." : "请求或返回内容过大。"
        case .declined: return en ? "The provider declined this request." : "提供方未接受此请求。"
        case .noAnswer: return en ? "The turn ended without a final answer." : "本轮结束，客户端没有返回最终答复。"
        case .failed: return en ? "The request was interrupted. Check progress before retrying." : "请求中断，请先检查进展，避免重复执行。"
        }
    }
}
