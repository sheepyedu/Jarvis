import SwiftUI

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
extension WorkSession {
    var currentGoal:WorkGoal? {
        guard agent == .codex || agent == .dsh else{return nil}
        guard !journals.isEmpty else{return nil}
        for row in lines.reversed() where row.mine {
            if let goal=journals[row.id]?.goal {return goal.status=="cleared" ? nil : goal}
        }
        return nil
    }
    var goalScope:String {
        let source=memoryApp.map {WorkMemoryGrant($0,scope:memoryScope,owner:address,turn:runID).sourceKey}
        return WorkLaunch.digest([address.uuidString,folder?.standardizedFileURL.path ?? "",access.rawValue,
                                  source ?? memoryScope.signature, String(toolsEnabled),options.model])
    }
    @discardableResult func startGoal(_ argument:String,english:Bool)->Bool {
        let action=argument.lowercased()
        let prior=currentGoal
        if active {
            if ["pause","clear"].contains(action),live?.controlGoal(clear:action=="clear")==true {return true}
            error=english ? "Wait for this turn or pause the current goal." : "请等待本轮结束，或暂停当前目标。"
            return false
        }
        if agent == .dsh,action=="clear",let prior,
           let line=lines.last(where:{$0.mine && journals[$0.id]?.goal == prior}) {
            // The goal is managed by Jarvis. Forget the local objective even
            // if the native DSH session was removed or now has different access.
            journals[line.id]?.goal?.status="cleared"
            WorkHistory.shared.remember(self)
            error=nil
            return true
        }
        let control=["pause","resume","clear"].contains(action)
        guard files.isEmpty,followUps.isEmpty,!argument.isEmpty,
              !control || (prior != nil && action != "pause"),
              control || prior == nil || prior?.status == "complete" else {
            error=english ? "Check the current goal, queued tasks and attachments." : "请先处理当前目标、排队任务和附件。"
            return false
        }
        return submit("/goal "+argument,english:english,goal:GoalRequest(objective:argument,scope:goalScope,
            prior:control ? prior:nil,clear:action=="clear",english:english))
    }
}

struct WorkGoalBar:View {
    @ObservedObject var work:WorkSession
    let goal:WorkGoal
    let en:Bool
    var body:some View {
        let running=work.active && (work.live?.goalRequest != nil || work.live?.intentGoalScope != nil)
        HStack(spacing:9) {
            Image(deskIcon:goal.status=="complete" ? "checkmark.circle.fill":"target").foregroundStyle(.tint)
            VStack(alignment:.leading,spacing:3) {
                Text(verbatim:goal.objective).lineLimit(2).deskFont(.callout.weight(.medium)).help(goal.objective)
                let label=goal.status=="active" && !running ? (en ? "Interrupted":"已中断"):goal.label(en)
                Text(work.agent == .dsh ? "Jarvis Goal · \(label) · \(goal.seconds)s" : "Goal · \(label) · \(goal.tokensUsed) tokens · \(goal.seconds)s").deskFont(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
            if goal.status != "complete" {
                Button { work.startGoal(running ? "pause":"resume",english:en) } label:{
                    Image(deskIcon:running ? "pause.fill":"play.fill")
                }.deskBarControl()
                .help(running ? (work.agent == .dsh ? (en ? "Pause now":"立即暂停") : (en ? "Pause after this turn":"本轮后暂停")) : (en ? "Resume":"继续"))
                .disabled(work.active && (!running || goal.status != "active"))
            }
            Button {work.startGoal("clear",english:en)} label:{Image(deskIcon:"xmark")}
                .deskBarControl()
                .help(en ? "Clear goal":"移除目标").disabled(work.active && !running)
        }.padding(10).background(.indigo.opacity(0.08),in:.rect(cornerRadius:12))
    }
}
