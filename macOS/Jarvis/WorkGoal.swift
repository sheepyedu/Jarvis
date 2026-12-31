import Foundation

struct WorkGoal: Codable, Sendable, Equatable {
    let threadId:String
    let objective:String
    var status:String
    let tokensUsed:Int
    let seconds:Int
    let scope:String
    init?(_ data:[String:Any],scope:String) {
        guard let id=data["threadId"] as? String,!id.isEmpty,let title=data["objective"] as? String,
              let status=data["status"] as? String else{return nil}
        self.threadId=id; self.objective=title; self.status=status; self.scope=scope
        tokensUsed=data["tokensUsed"] as? Int ?? 0
        seconds=data["timeUsedSeconds"] as? Int ?? 0
    }
    func label(_ en:Bool)->String {
        switch status {
        case "active": return en ? "In progress":"执行中"
        case "paused": return en ? "Paused":"已暂停"
        case "complete": return en ? "Completed":"已完成"
        case "cleared": return en ? "Goal removed":"已移除目标"
        case "budgetLimited","usageLimited": return en ? "Usage limit reached":"已达用量上限"
        default:return en ? "Blocked":"受阻"
        }
    }
}
struct GoalRequest:Sendable {
    let objective:String
    let scope:String
    var history:String = ""
    var prior:WorkGoal?
    var clear=false
    var english:Bool
}
