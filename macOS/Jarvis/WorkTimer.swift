import SwiftUI

// Decode old timer targets so they cannot run as regular Jarvis schedules.
struct WorkTimerTarget: Codable, Equatable {
    let session:UUID
    let agent:WorkAgent
    let folder:URL
    let access:String
    let scope:WorkMemoryScope
    let options:WorkOptions
    let tools:Bool
}

extension TodoSchedule {
    static func draft(_ text:String,now:Date=Date())->TodoSchedule {
        var job=TodoSchedule(prompt:text,date:now.addingTimeInterval(3600),frequency:.once)
        let parts=text.split(maxSplits:1,whereSeparator:\.isWhitespace)
        if parts.count==2,let unit=parts[0].last,let factor=([Character("m"):60,"h":3600,"d":86400])[unit],
           let n=Int(parts[0].dropLast()),(1...36500).contains(n) {
            job.date=now.addingTimeInterval(TimeInterval(n*factor))
            job.prompt=String(parts[1])
        }
        return job
    }
}
