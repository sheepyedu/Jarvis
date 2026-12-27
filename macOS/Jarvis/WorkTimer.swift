import SwiftUI

struct WorkTimerTarget: Codable, Equatable {
    let session:UUID
    let agent:WorkAgent
    let folder:URL
    let access:String
    let scope:WorkMemoryScope
    let options:WorkOptions
    let tools:Bool

    @MainActor init?(_ work:WorkSession) {
        guard let path=work.folder,path.isFileURL,work.job==nil,work.homeThread==nil,!work.homeEditor,
              work.lines.first?.origin?.target==nil else{return nil}
        session=work.address;agent=work.agent;folder=path.standardizedFileURL
        scope=work.memoryScope;access=work.access.rawValue;options=work.options;tools=work.toolsEnabled
    }
    static func draft(_ text:String,for target:Self?,now:Date=Date())->TodoSchedule {
        var job=TodoSchedule(prompt:text,date:now.addingTimeInterval(3600),frequency:.once,work:target)
        let parts=text.split(maxSplits:1,whereSeparator:\.isWhitespace)
        if parts.count==2,let unit=parts[0].last,let factor=([Character("m"):60,"h":3600,"d":86400])[unit],
           let n=Int(parts[0].dropLast()),(1...36500).contains(n) {
            job.date=now.addingTimeInterval(TimeInterval(n*factor))
            job.prompt=String(parts[1])
        }
        return job
    }
}

extension TodoPlanner {
    // Claim on the main actor before launching. A long briefing or a busy tab
    // must not delay unrelated schedules. Each target gets a fresh memory grant.
    func tickWork(_ app:JarvisStore,now:Date=Date()) {
        guard !app.storageProblem,!app.firstRunning,!Task.isCancelled else{return}
        guard jobs.contains(where:{$0.work != nil && $0.enabled && !$0.running && $0.date<=now}) else{return}
        // This timer can be the first launch task on a cold start.
        WorkHistory.shared.load(app.home)
        for var job in jobs where job.enabled && !job.running && job.date<=now {
            guard let target=job.work else{continue}
            let work=WorkHistory.shared.scheduled(target.session,in:app)
            if let work,work.busyClosing || work.peerTurn != nil || work.handling != nil {continue}
            job.running=true;job.lastRun=now;job.failed=false;job.result=nil
            if let next=job.next(after:now){job.date=next}else{job.enabled=false}
            guard save(job) else{return}
            let id=job.id
            func finish(_ result:String?,_ error:String?=nil) {
                var value=self.jobs
                guard let i=value.firstIndex(where:{$0.id==id && $0.running}) else{return}
                value[i].running=false
                value[i].failed=result==nil
                value[i].result=(error ?? result).map {String($0.prefix(30000))}
                if self.commit(value),result==nil {
                    let final=value[i]
                    Task {await DreamNotifications.shared.scheduleFinished(final,app:app)}
                }
            }
            guard let work,WorkTimerTarget(work)==target else{
                finish(nil,app.t("会话、目录或权限已改变，请打开原会话并重新设置定时任务。","Session unavailable or permissions changed. Open the original session and reconfigure this schedule."))
                continue
            }
            let body=app.t("执行定时任务","Run scheduled task")+"\n"+job.prompt
            let accepted=work.submit(body,english:app.english) { [weak work] outcome in
                if case .success(let key)=outcome,let line=work?.lines.last(where:{$0.id==key && !$0.mine}) {finish(line.text)}
                else {finish(nil,work?.error)}
            }
            if !accepted {finish(nil,work.error)}
        }
    }
}

struct WorkScheduleBar:View {
    @ObservedObject var planner:TodoPlanner
    let session:UUID
    let en:Bool
    let edit:(TodoSchedule)->Void
    var body:some View {
        let jobs=planner.jobs.filter{$0.work?.session==session}
        if !jobs.isEmpty {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:8) {
                    ForEach(jobs) {job in
                        Button {edit(job)} label:{
                            HStack(spacing:6) {
                                Image(systemName:job.running ? "clock.arrow.circlepath":"calendar.badge.clock")
                                Text(verbatim:job.prompt).lineLimit(1).frame(maxWidth:150)
                                Text(status(job)).foregroundStyle(.secondary)
                            }.font(.callout).padding(.horizontal,10).padding(.vertical,6)
                                .background(Aizuri.well, in: .rect(cornerRadius: Aizuri.smallRadius))
                        }.buttonStyle(.plain).disabled(job.running).help(job.prompt)
                    }
                }
            }.fixedSize(horizontal:false,vertical:true)
        }
    }
    private func status(_ job:TodoSchedule)->String {
        if job.running {return en ? "Running":"执行中"}
        if job.failed {return en ? "Failed":"执行失败"}
        if job.enabled {return job.date.formatted(date:.abbreviated,time:.shortened)}
        if job.lastRun != nil {return en ? "Completed":"已完成"}
        return en ? "Disabled":"已暂停"
    }
}
