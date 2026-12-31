# Apple 日历 · 接入指南

[连接器总览](../../CONNECTORS.md) · 开发手册 · [Apple EventKit](https://developer.apple.com/documentation/eventkit/accessing-the-event-store)

## 用户操作与权限

**只需日历权限，无需完全磁盘访问。** 在系统设置的日历项中为 MemoraX Work.app 单独授权。

1. 确认目标账号已在 Mac 的“日历”应用中出现。当前范围是 EventKit 可见的本机日历，包括已经同步到此处的云端账号。未在系统里配置的 Google、飞书或学校账号不会自动出现。无需提供 Apple ID 或密码。
2. 首次接入时由下方 `authorize` 命令发起请求，系统弹出 MemoraX Work 的访问请求后选择“完全访问”。仅添加权限无法查询事件。系统授权范围包含编辑能力，MemoraX Work 只读日程，未实现编辑或删除功能。首次授权被拒后，可在「系统设置 → 隐私与安全性 → 日历」中调整该应用权限。
3. 查看日历列表，选择想导入的日历和日期。勾选全部会包含后来新增的日历。默认是当前本地日期前后各 30 天，共 61 个自然日。开发版不传筛选参数时首次读取全部可见日历。
4. 同步后可查询标题、地点、起止时间、全天或重复标记。重复日程按每次发生分别显示。日程只表明计划，无法证明本人出席。全天事件的结束日期不计入活动日。

## 首次设置与核验

在 MemoraX Work 的日历子项点击「日历授权」，或使用下面的命令。日历授权、范围管理、读取都使用主程序。

```sh

"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar authorize
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar probe
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar list
```

确认使用默认日期与已选日历后再执行。首轮若只需个别日历，跳至下一个示例，避免默认导入全部。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar sync
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar agenda --limit 10
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar search --keyword '组会'
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar status
```

只取特定日历时将占位符换成 list 中的 id，可重复传 --include。使用单独的 profile 便于试验。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar sync --profile work --include '<日历 ID>' --start 2026-12-01 --end 2027-01-01
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar agenda --profile work --start 2026-12-18 --end 2026-12-19
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli calendar get --profile work '<日程 ID>'
```

同一 profile 会记住上次成功同步的日历选择。重新选择全部时传 `--include '*'`。手动指定日期仅对本次生效。搜索只查快照，agenda 按开始时间正序，search 倒序。新快照会替换当前 profile 的旧记录。

## 退出与清理

当前没有常驻任务。停止调用即可停止更新。在系统设置中撤销权限不会自动擦除缓存。清理默认快照运行 `jarvis-connect calendar purge --confirm`，其他配置另加 --profile。清理不影响系统原件。若日历被移除或改了身份，请重新 list，再显式更新选择。出现权限或范围错误时旧快照会保留。
