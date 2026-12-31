# Mac 应用使用记录 · MemoraX Work 连接器

[统一接入、后台与迁移](../../docs/JARVIS.md) · 开发手册 · [Apple 前台应用接口](https://developer.apple.com/documentation/appkit/nsworkspace/frontmostapplication)

## 用户操作与权限

1. **只看现在**。单次查询 `usage now` 通过 NSWorkspace 获取当前前台应用，不读取历史库，不需要为此开启完全磁盘访问。不会保存样本或开启持续监听。
2. **查询历史**。从内置的 **MemoraX Work 连接器** 使用「应用使用」，无需单独导入。先用MemoraX Work 主程序检查本机活动历史库。若文件存在但系统拒绝访问，再决定是否在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」开启 `~/Applications/MemoraX Work.app`。授权范围超出历史库，拒绝时仍可尝试单次查询。无需账号、密码、辅助功能或屏幕录制权限。
3. 确认日期与要排除的应用。首次默认读取今天和之前 6 天到当前时刻，按本地自然日切分。同步后核对最近更新、时间范围和汇总结果。空结果不代表未使用电脑。
4. 只读取本机可用的应用标识和起止时刻，剔除已知息屏区间，同一秒至多计给一个应用。不采集窗口标题、网页、剪贴板、按键或截图。亮屏无人操作、未记录的锁屏及记录延迟都会影响结果。数据不适合用于考勤或绩效判断。

## 设置与核验

在 `connectors` 目录使用已安装的环境。当前前台应用可单独查询。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli usage now
```

历史模式按[统一接入说明](../../docs/JARVIS.md)确认主应用已安装。先检查本机来源，确认读取范围后再同步。本地状态、汇总和检索命令只使用缓存。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis usage probe
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis usage sync
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis usage status
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli usage summary
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli usage summary --start 2026-12-18 --end 2026-12-19
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli usage search --keyword 'com.apple' --limit 5
```

`probe` 汇总源库正时长记录数及时间边界，覆盖所有应用，不展示具体名称。历史模式依赖 macOS 内部格式。源库不存在、系统限制或格式变化均可能导致失败，增加权限不能解决所有问题。汇总单位为秒，按应用 Bundle ID 及日期统计。`coverage` 仅代表请求范围。按日查快照时不含右侧边界，跨界区间只累计重叠部分。

MemoraX Work 主程序使用默认配置。按完整 Bundle ID 排除，可重复传 `--exclude`。下例同步时排除「备忘录」，直到用户主动清除或替换排除列表。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli jarvis usage sync --exclude com.apple.Notes
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli usage summary
```

## 停用与清理

- 每次同步替换同一 profile 的本地快照。传 `--exclude` 时替换原有排除列表，不传时沿用。`now` 也尊重同一配置的排除项。要重新纳入所有应用，确认后才使用 `jarvis-connect jarvis usage sync --clear-exclusions`。旧版 `jarvis-connect usage sync` 支持其他 profile，直接使用调用宿主的访问能力。日常历史读取应走MemoraX Work 主程序，无需给开发终端或解释器授权。
- 关闭「用于 MemoraX Work」只影响桌面使用。若启用了统一后台，请按[统一说明](../../docs/JARVIS.md)移出该项。其他来源仍需访问时保留共用权限。
- 经用户确认后，`jarvis-connect usage purge --confirm` 删除默认配置的快照与筛选列表，不改系统记录或其他配置。清理其他配置时需另加 `--profile` 并指定名称。
