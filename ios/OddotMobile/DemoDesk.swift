import Foundation
import OddotMobileCore

/// Synthetic records never alias a paired Mac's cache or credentials.
enum DemoDesk {
    static func snapshot(_ english: Bool) -> SyncSnapshot {
        func t(_ zh: String, _ en: String) -> String { english ? en : zh }
        func ago(_ minutes: Int) -> Date { Date().addingTimeInterval(Double(-60 * minutes)) }
        let tasks: [MobileTodo] = [
            .init(
                text: t("确认移动端的发布清单", "Check the mobile release list"), due: ago(-50), priority: true,
                taskDomain: "Work", rev: 6, fieldRevs: ["text": 6]),
            .init(
                text: t("把研究简报发给林澈", "Send the brief to Lin"), due: ago(80), taskDomain: "Mail",
                proposedCompletion: .init(reason: t("邮件已发出，附件包含最终版简报。", "Your sent mail includes the final brief."))),
            .init(text: t("整理周五的访谈记录", "Organize Friday’s interviews"), due: ago(-1400), dreamManaged: true),
            .init(text: t("和家人确认出行时间", "Check travel dates with family"), taskDomain: t("生活", "Life")),
            .init(text: t("完成首页交互走查", "Review the home screen"), finished: ago(34)),
            .init(text: t("更新实验周报", "Update the lab report"), finished: ago(176)),
            .init(text: t("同步设计资料", "Sync design assets"), finished: ago(253)),
        ]
        let chats: [MobileChat] = [
            .init(
                title: t("同步队列的重试策略", "Retrying queued changes"),
                entries: [
                    .init(user: true, text: t("今天的同步测试结果怎么样？", "How did today’s sync tests go?")),
                    .init(
                        user: false,
                        text: t(
                            "**三轮测试都通过了。** 手机切换网络后，待办会自动同步。需要你确认的只有一处冲突。",
                            "**All three runs passed.** To-dos synced after the network switch. One edit needs your review."
                        ), tools: [t("读取测试日志", "Read test log"), t("核对同步记录", "Compare sync records")]),
                    .init(user: true, text: t("断网后怎样避免重复提交？", "How do we prevent duplicate sends?")),
                    .init(
                        user: false,
                        text: t(
                            "重试时沿用同一个 **操作编号**。Mac 收到重复请求，会直接返回上次的回执。",
                            "Reuse the **operation ID** each time. The Mac returns its original receipt on retries.")
                            + "\n\n```swift\nlet id = UUID().uuidString\ntry queue.enqueue(op: op, body: body,\n                  opId: id)\n```\n"
                            + t("高风险操作离线 $t > 300s$ 后需确认。", "Confirm risky actions when $t > 300s$.")),
                ], updated: ago(8)),
            .init(
                title: t("下周的产品评审", "Next week’s design review"),
                entries: [
                    .init(user: true, text: t("帮我准备一份评审提纲。", "Prepare a review agenda.")),
                    .init(
                        user: false,
                        text: t("先看新用户的连接流程，再看语音和弱网体验。", "Start with pairing, then review voice and offline behavior.")),
                ], updated: ago(90)),
        ]
        let memories: [MobileMemory] = [
            .init(
                title: t("林澈", "Lin"), body: t("负责交互设计，每周五一起复盘。", "Product designer. We review work on Fridays."),
                category: .people, state: 2, pinned: true, interactions: 125, peopleGroup: .friends),
            .init(
                title: t("夏安", "An"), body: t("研究搭档，关注多设备同步。", "Research partner on device sync."), category: .people,
                state: 4, interactions: 44),
            .init(title: t("徐明", "Ming"), body: t("语音项目合作者", "Voice engineer"), category: .people, state: 4, interactions: 18),
            .init(title: t("周禾", "He"), body: t("徒步与摄影", "Hiking and photography"), category: .people, state: 1, interactions: 5),
            .init(title: t("小鹿", "Lu"), body: t("一起策划秋季展览", "Autumn exhibition"), category: .people, state: 1, interactions: 1),
            .init(
                title: t("妈妈", "Mom"), body: t("周日一起吃饭", "Sunday lunch"), category: .people, state: 1, interactions: 89,
                peopleGroup: .family),
            .init(
                title: t("姐姐", "Sis"), body: t("一起计划旅行", "Trip planning"), category: .people, state: 1, interactions: 13,
                peopleGroup: .family),
            .init(
                title: t("奇异点移动端", "Oddot Mobile"), body: t("完成弱网恢复与语音体验验收。", "Test voice and network recovery."),
                category: .projects, state: 1, pinned: true),
            .init(
                title: t("城市声音档案", "City sound archive"), body: t("录制雨夜的街道", "Record a rainy evening"),
                category: .projects),
            .init(title: t("春季展览", "Spring exhibition"), category: .projects),
            .init(title: t("复查视觉稿", "Review artwork"), category: .tasks, state: 2),
            .init(title: t("整理路演素材", "Organize pitch materials"), category: .tasks, state: 1),
            .init(
                title: t("全双工语音", "Duplex audio"), body: t("打断时先停止本机播放。", "Stop local playback first."),
                category: .knowledge, state: 2),
            .init(title: t("并发编辑", "Concurrent edits"), category: .knowledge),
            .init(title: t("交互反馈", "Interaction feedback"), category: .knowledge),
            .init(
                title: t("晨跑路线", "Morning run"), body: t("从河畔公园出发，沿南岸跑五公里。", "Five kilometers along the river."),
                category: .life),
            .init(title: t("周末摄影", "Weekend photography"), category: .life),
        ]
        let work: [MobileWorkSession] = [
            .init(
                agent: .codex, title: t("验证弱网下的同步恢复", "Verify sync recovery"), cwd: "~/Projects/Oddot",
                access: .workspaceWrite, hostName: "Mac Studio", status: "waiting", live: true,
                gates: [
                    .init(
                        question: t("允许写入新的回归测试并重新运行？", "Write and run the new regression tests?"),
                        choices: ["approve", "deny"])
                ],
                lines: [
                    .init(
                        seq: 1, text: t("检查切换网络后的重复提交。", "Check duplicate submissions after handover."), mine: true,
                        sentAt: ago(12)),
                    .init(seq: 2, text: "✓ SyncProjection   18/18\n✓ OfflineQueue     12/12", sentAt: ago(8)),
                    .init(
                        seq: 3,
                        text: t(
                            "已复现两端同时编辑时间的情形，准备增加回归用例。", "Reproduced concurrent date edits. A regression case is ready."),
                        sentAt: ago(3)),
                ],
                startedAt: ago(12), updated: ago(3), liveText: t("等待确认后继续运行回归测试。", "Waiting to run regression tests.")),
            .init(
                agent: .antigravity, title: t("优化首页极光动效", "Refine aurora motion"), cwd: "~/Studio", access: .readOnly,
                hostName: "Studio • 02", isRemote: true, status: "running", live: true, startedAt: ago(9), updated: ago(2),
                liveText: t("正在比对浅色与深色画面…", "Comparing light and dark frames…")),
            .init(
                agent: .claude, title: t("整理访谈中的产品反馈", "Summarize product interviews"), cwd: "~/Research",
                status: "running", live: true, startedAt: ago(4), updated: ago(1),
                liveText: t("已归纳 8 条建议，正在合并相似项。", "Grouping eight suggestions.")),
            .init(
                agent: .dsh, title: t("生成本周实验摘要", "Write the weekly lab digest"), cwd: "~/Research", status: "done",
                updated: ago(45), liveText: t("已生成本周摘要，包含三项后续计划。", "Report ready with three follow-ups.")),
        ]
        let digest = MobileDreamDigest(
            summary: t(
                "把访谈笔记和今天的设计评审归到了同一项目，补全了林澈的分工。",
                "Linked interview notes to today’s design review and updated Lin’s role."), at: ago(23),
            nextRun: ago(-97), status: "idle",
            proposals: [
                .init(
                    title: t("合并两份项目笔记", "Merge two project notes"),
                    body: t(
                        "「移动助手」与「奇异点移动端」的成员和里程碑一致。",
                        "Mobile Assistant and Oddot Mobile share milestones and owners."))
            ],
            questions: [
                .init(
                    title: t("下周还要保留周五复盘吗？", "Keep next Friday’s review?"),
                    body: t("最近三周都在周五下午与林澈一起复盘。", "You and Lin met on the last three Fridays."), kind: "question")
            ])
        let review = MobileDailyReview(
            hourlyActivity: [
                ["id": "work", "hours": [0, 0, 0, 0, 0, 0, 1, 3, 5, 9, 13, 10, 4, 6, 11, 17, 13, 7, 5, 9, 6, 3, 1, 0]]
            ],
            completedTodos: tasks.filter(\.isFinished),
            dailySummary: t(
                "今天的重点是移动端同步。上午完成了交互走查，下午验证了断线恢复和冲突提示。",
                "Today focused on sync. You reviewed interactions and tested reconnects and conflicting edits."),
            weeklySummary: t(
                "本周推进了三个项目。下一步是与设计团队一起验收语音体验。", "Three projects moved forward. Next, review voice with the design team."
            ))
        return .init(
            syncCursor: 42, chats: chats, todos: tasks, memories: memories, workSessions: work, dreamDigest: digest,
            dailyReview: review, maxMobileAccess: .workspaceWrite)
    }

    static func transport(_ snapshot: SyncSnapshot) -> LoopbackTransport {
        LoopbackTransport { req in
            switch req.op {
            case "voice.start":
                return req.response(body: [
                    "voice_session_id": .string(UUID().uuidString), "turn_id": 1,
                    "sample_rate": req.body["sample_rate"] ?? 24000,
                ])
            case "sync.snapshot": return try req.response(body: MobileJSON.body(snapshot))
            case "sync.delta": return req.response(body: ["events": []])
            case "review.get":
                var page = snapshot.dailyReview ?? .init()
                page.dateISO = req.body["date_iso"]?.string ?? ""
                let day = Int(page.dateISO.suffix(2)) ?? 0
                if !page.dateISO.isEmpty {
                    page.hourlyActivity = [["hours": .array((0..<24).map { .int($0 < 7 ? 0 : ($0 * 29 + day) % 16) })]]
                }
                return try req.response(body: MobileJSON.body(page))
            default: return req.response(body: ["ok": true])
            }
        }
    }
}
