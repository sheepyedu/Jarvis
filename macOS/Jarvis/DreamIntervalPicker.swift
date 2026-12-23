import SwiftUI

struct DreamIntervalPicker: View {
    @ObservedObject var runtime = DreamRuntime.shared
    @EnvironmentObject var app: JarvisStore
    @State private var value = ""
    @State private var custom = false
    @State private var failed = false
    private func apply(_ minutes: Int) {
        failed = !runtime.setInterval(minutes, app: app)
        if !failed { custom = false }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(app.t("整理间隔", "Check interval"), systemImage: "timer")
                Spacer()
                Menu(runtime.history.intervalLabel(app.english)) {
                    ForEach(DreamHistory.intervals, id: \.self) { n in
                        Button {
                            apply(n)
                        } label: {
                            let name = DreamHistory(intervalMinutes: n).intervalLabel(app.english)
                            if runtime.history.minutes == n {
                                Label(name, systemImage: "checkmark")
                            } else {
                                Text(name)
                            }
                        }
                    }
                    Divider()
                    Button(app.t("自定义分钟数…", "Custom minutes…")) {
                        value = String(runtime.history.minutes)
                        custom = true
                    }
                }.fixedSize().accessibilityIdentifier("dream.interval")
            }
            if custom {
                HStack {
                    TextField("1–1440", text: $value).frame(width: 70)
                    Text(app.t("分钟", "minutes"))
                    Spacer()
                    Button(app.t("取消", "Cancel")) { custom = false }
                    Button(app.t("应用", "Apply")) { if let n = Int(value) { apply(n) } }
                        .disabled(!(1...1440).contains(Int(value) ?? 0))
                }
            }
            if failed {
                Text(app.t("整理正在运行或设置未保存，请稍后重试。", "Busy or unable to save. Try again shortly.")).foregroundStyle(
                    .orange)
            }
        }.disabled(runtime.running != nil)
    }
}
