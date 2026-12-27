import Foundation

/// Persist a category with the originating message, never stderr, prompts or credentials.
enum ChatFailure: String, Codable, Sendable {
    case notInstalled, launch, authorization, timeout, tooLarge, declined, noAnswer, failed
    case dshCredentials, dshQuota, dshConnection, dshWorkspace, dshModel, dshPermission
    case hookBlocked
    init(_ error: Error) {
        if error is ModelInputHooks.Blocked { self = .hookBlocked; return }
        switch error as? WorkIssue {
        case .notInstalled: self = .notInstalled
        case .launch: self = .launch
        case .authorization: self = .authorization
        case .timeout: self = .timeout
        case .tooLarge: self = .tooLarge
        case .contentRestricted: self = .declined
        case .noAnswer: self = .noAnswer
        case .dshCredentials: self = .dshCredentials
        case .dshQuota: self = .dshQuota
        case .dshConnection: self = .dshConnection
        case .dshWorkspace: self = .dshWorkspace
        case .dshModel: self = .dshModel
        case .dshPermission: self = .dshPermission
        default: self = .failed
        }
    }
    var canReselectDSH: Bool {
        switch self {
        case .dshCredentials, .dshQuota, .dshConnection, .dshModel: return true
        default: return false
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
        case .dshCredentials: return en ? "DSH authentication failed. Check this provider’s API key or sign-in in DeepSeek Harness, or choose another model in a new chat." : "DSH 认证失败。请在 DeepSeek Harness 检查所选渠道的 API 密钥或登录状态，也可新建对话另选模型。"
        case .dshQuota: return en ? "This DSH provider has reached a quota or rate limit. Check your plan or try later." : "DSH 所选渠道额度不足或已限流。请检查额度或稍后重试。"
        case .dshConnection: return en ? "DSH could not reach the model service. Check the provider or local gateway. Verify progress before retrying." : "DSH 未能连接模型服务。请检查所选渠道或本地网关，重试前先核对进展。"
        case .dshWorkspace: return en ? "DSH cannot access the workspace. Check the folder and its permissions." : "DSH 无法访问工作目录，请检查路径及文件夹权限。"
        case .dshModel: return en ? "DSH could not confirm the selected provider, model or reasoning setting. Refresh the list in a new chat." : "DSH 无法确认所选渠道、模型或思考强度。请新建对话，刷新列表后重新选择。"
        case .dshPermission: return en ? "This DSH session has different permissions. Match the original access level, or start a new conversation." : "当前权限与 DSH 原会话不一致。请匹配原会话权限，或新建对话。"
        case .hookBlocked: return en ? "The input hook blocked this request. Check Connectors → Hook." : "模型输入 Hook 已阻止发送，请检查「连接器 → Hook」。"
        case .failed: return en ? "The request was interrupted. Check progress before retrying." : "请求中断，请先检查进展，避免重复执行。"
        }
    }
}
