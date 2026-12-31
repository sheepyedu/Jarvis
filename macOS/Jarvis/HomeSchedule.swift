import SwiftUI

enum HomeSchedule {
    static var tool:WorkBridge.Dict {
        let properties:WorkBridge.Dict=[
            "prompt":["type":"string","description":"What to do at trigger time. Do not include secrets."],
            "minutes":["type":"integer","minimum":1,"maximum":525600],
            "at":["type":"string","description":"ISO 8601 timestamp including UTC offset"],
            "frequency":["type":"string","enum":TodoSchedule.Repeat.allCases.map(\.rawValue)] as WorkBridge.Dict
        ]
        return ["type":"function","name":"jarvis_schedule",
                "description":"Offer a local MemoraX Work scheduled prompt for confirmation. Supply either minutes from now or at, never both. Runs without chat history or tools. Returns the actual saved ID only after the user confirms.",
                "inputSchema":["type":"object","properties":properties,"required":["prompt","frequency"],"additionalProperties":false] as WorkBridge.Dict]
    }
    static func decode(_ args:WorkBridge.Dict,now:Date=Date())->TodoSchedule? {
        guard let prompt=(args["prompt"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines),
              !prompt.isEmpty,prompt.count<=2000,
              let repeatMode=TodoSchedule.Repeat(rawValue:args["frequency"] as? String ?? "once") else{return nil}
        let date:Date
        if let n=args["minutes"] as? Int,(1...525600).contains(n),args["at"]==nil,
           let number=args["minutes"] as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID() {
            date=now.addingTimeInterval(TimeInterval(60*n))
        } else if let time=args["at"] as? String,args["minutes"]==nil,let value=ISO8601DateFormatter().date(from:time),value>now {
            date=value
        } else {return nil}
        var job=TodoSchedule(prompt:prompt,date:date,frequency:repeatMode)
        if repeatMode == .weekdays,!(2...6).contains(Calendar.current.component(.weekday,from:date)),let next=job.next(after:date){job.date=next}
        return job
    }
    static func confirmation(_ job:TodoSchedule,en:Bool)->AgentQuestion {
        let when=job.date.formatted(date:.abbreviated,time:.standard)+" · "+job.frequency.title(en)
        let title=(en ? "Save this task in MemoraX Work?" : "将定时任务保存到 MemoraX Work？")+"\n"+when+"\n"+job.prompt
        return AgentQuestion(id:"save",title:title,choices:[
            .init(label:en ? "Save":"保存",detail:en ? "Runs on this Mac while MemoraX Work is open. May use quota." : "由本机 MemoraX Work 运行，可能消耗额度。"),
            .init(label:en ? "Cancel":"取消",detail:en ? "Do not schedule":"不创建任务")
        ],allowsText:false)
    }
}

extension GoalRequest {
    static func requested(_ input:String)->Bool {
        input.range(of:#"(?i)(?:创建|设立|设置|启动|开启|新建|设定|添加|建|开)\s*(?:一?个)?\s*(?:goal\b|目标模式|目标任务)|\b(?:set(?:\s+up)?|create|start|enable|activate)\s+(?:a\s+|an?\s+|the\s+)?goal\b"#,options:.regularExpression) != nil
    }
}

struct HomeRunBar:View {
    @EnvironmentObject var app:JarvisStore
    @ObservedObject var planner:TodoPlanner
    let chat:UUID
    let goal:WorkGoal?
    let control:(String)->Void
    let edit:(TodoSchedule)->Void
    var body:some View {
        let running=app.pending==chat && app.liveGoal != nil
        if let goal,goal.status != "cleared" {
            HStack(spacing:9) {
                Image(deskIcon:"target").foregroundStyle(.tint)
                VStack(alignment:.leading,spacing:2) {
                    Text(verbatim:goal.objective).lineLimit(2).help(goal.objective)
                    Text("Goal · "+(goal.status=="active" && !running ? app.t("已中断","Interrupted") : goal.label(app.english))+" · \(goal.tokensUsed) tokens")
                        .foregroundStyle(.secondary).deskFont(.caption)
                }
                Spacer()
                if goal.status != "complete" {
                    Button(running ? app.t("暂停","Pause"):app.t("继续","Resume")){control(running ? "pause":"resume")}
                }
                Button(app.t("移除","Clear")) {control("clear")}
            }.disabled(app.pending != nil && !running)
                .deskFont(.callout).padding(10).background(.indigo.opacity(0.08),in:.rect(cornerRadius:12))
        }
        let related=planner.jobs.filter{$0.homeChat==chat}
        if let first=related.first(where:{$0.enabled || $0.running}) ?? related.max(by:{ $0.date<$1.date }) {
            HStack {
                Button {edit(first)} label:{
                    Label(first.prompt,deskIcon:"clock").lineLimit(1)
                }.disabled(first.running)
                Spacer()
                Text(first.running ? app.t("执行中","Running") : first.enabled ? first.date.formatted() :
                     first.failed ? app.t("执行失败","Failed") : first.lastRun==nil ? app.t("已停用","Disabled") : app.t("已执行","Ran"))
                Button(app.t("查看定时任务","Schedules")) {planner.showScheduled=true;app.mode = .tasks}
            }.deskFont(.callout).buttonStyle(.borderless).padding(.horizontal,5)
        }
    }
}
