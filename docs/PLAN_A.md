# Jarvis 1.07 (76) · 方案 A 合并与验证

## 交付范围

- 双亲合并 `b4e7ab0`（Flow #50）和 `3f0c374`（#51）。保留 v1.04–v1.06 的祖先链和 #51 的私有 Mac CI 路由。Xcode 工程由生成器产生。构建支持 `ZSTD_LIBRARY` 和 `JARVIS_ZSTD_LIBRARY`。
- 打开「记忆 → 资料 → 资料精读」。沿用 Flow 上传、飞书授权及版本判断。项目可共用资料库副本，按项目保存 DreamLite SQLite 账本。提供离线原文检索、引文回查和按来源统计的覆盖进度。[使用说明](PROJECT_RESEARCH.md)
- 资料不进入 V4 的定时整理、报告和首页回查。V4 继续处理日常来源。保留内部 Dream MCP 与 AgentHub，移除独立研究导入、方舟、独立 Codex 传输、外部共享 MCP、旧研究引擎和保留双版本的入口。旧版 Research 文件与既有 V4 卡片不自动迁移或清理。
- 只有明确确认的精读操作才能调用 Flow 的 `WorkBridge.execute`。复用受限模式、输入钩子、登录和拒绝处理。规划和写入使用 medium，对账使用 high。每次确认最多 48 次调用、355,000 个输入字符，按实际请求扣减，钩子改写后另有总量检查。界面记录请求次数与写入器输入字符，不估算供应商费用。

## 隐私与恢复

资料条目的 UUID 标识来源，副本目录 UUID 标识不可变修订。撤下的提交点是索引原子替换。缺失或被替换的旧修订立即失效。重新打开资料库会清理孤立副本，并逐项目重放失效清理。索引丢失时拒绝把已有资料库当空库。损坏项目单独报错，其他项目继续清理。出现清理告警时仍可能有待删数据。

每个项目用事务和 SQLite `secure_delete` 清掉旧修订与所有接触过它的笔记版本。即使只引用了同批另一份资料，整批也会失效。独立批次保留。写入在内存快照上进行，发送前后复验项目代次和资料库指纹，实际写模型输入管道时持有共享锁。发布时再次比对授权状态。刷新、启动和普通整理均无权代替确认。待重整资料只有在重新取得覆盖全文的直接引文后才能出队，可跨多轮累积。

范围限于应用管理的本版资料副本、派生笔记、索引及账本。无法收回此前已交给提供方的内容，也不覆盖原件、远端副本、系统快照或第三方钩子自行保存的数据。撤下飞书导入副本和断开账号是独立操作。

## 验证方式

本机 Apple Silicon，Xcode 27.3，Python 3.12。所有流程使用临时 HOME、CFFIXED_USER_HOME 和 TMPDIR。桌面走真实 Swift、内置 Python、临时签名和模拟 Codex CLI。模型线级日志仅记录合成数据。未连接真人账号或将冻结资料送出本机。

| 检查 | 结果及范围 |
| --- | --- |
| `./check python` | 452 项连接器、3 项 DreamLite 存储、34 项移动中继测试通过，另含指南和远程协议检查 |
| `./check swift` | 资料库、64 种格式预览入口、Finance、签名更新、消息、原生来源、恢复、Dreaming 2.0、V4 A–F、组织、过滤、AgentHub、移动网关及 208 项 iOS 核心测试通过 |
| `./check gui` | 登录窗口、对话查找、待办创建与重启、首次使用导览通过 |
| `./check build` | 旧团队工具拒绝及新调度、远程媒体 7 组、隔离 Debug、语音、Watch 同步与双 SDK 编译通过。私有执行器保留的 `remote team` 项实际运行 AgentDispatchChecks |
| 附加回归 | 完整助手、记忆聊天、记忆工具 6 项工具 / 18 个 SQLite 来源 / 64 次调用、实包内部 Dream MCP 通过 |
| 精读与撤权 | 实际格式解析与 10 个规范原文哈希、跨项目清理、未确认零请求、重整、并发撤下、过期句柄、钩子改写与拦截、拒绝与未登录、磁盘写入失败、热日志恢复、UTF-8 与两种 UTF-16 残留扫描 |
| 沙盒 | 73 项单元测试。9 个严格端到端场景连续两轮全过，818 条断言、44 个原生截图，零跳过，报告校验通过。锁屏时外部 AX 窗口列表为空，改由进程内 AppKit 核对实际窗口的 PID、注册状态、AX 角色与标题 |
| 分发 | Release 应用及 ZIP 解包复验，签名、构建路径、凭据扫描、90 个原生文件、29 个 Python 分发包、22 条依赖边。10 个精读模块在源码、应用和 ZIP 中逐字节一致 |

## 离线算法对照

[回放脚本](../benchmarks/plan_a/replay.py) 从固定 v1.06 提交 `140f530` 读取旧内核。两边使用同一个确定性规划与写入替身。写入时不提供题目或答案，按相同顺序选候选并为收到的片段生成引文。逐项比对首轮请求摘要、预算、引文区间和回查结果。旧题已公开，只用于回归。未测在线模型生成的语义正确率。

- 11 组冻结材料的 33 个文件哈希全部匹配。共 1,294 份、263,791,711 个字符、127 个题面。首轮共 148 次请求，单组最高 20 次、268,282 个输入字符。两侧逐项一致。
- 148 个目标区间中，首轮挂证 45 个。原先首尾各 800 字最多完整覆盖 56 个。以金标开头最多 72 字作为原文定位探针，前 12 个窗口完整覆盖 144 个，4 个漏检来自 capital（3）和 mixed（1）。5 个缺失探针无命中。四组语言组合只用题面批号即可定位 48/48。定位探针使用已知线索，不代表问答通过率。
- 同预算三轮，74 份混合材料的累计覆盖由旧版 65,322 / 65,322 / 65,322 字，变为 65,322 / 88,901 / 88,901 字。两篇长文由 156,274 / 156,274 / 156,274 字，变为 156,274 / 174,506 / 192,738 字。长文仍有未读区间。
- 新种子 10776、96731 各生成 129 份同名中英文资料，含跨行表格、组合字符、旧收费与终版退款、百万字符尾部线索。按题面批号回查均为 129/129，首轮挂证各 52/129、48/129，和基线一致。
- `benchmarks/generalization_v106/audit.py` 另行复算历史 652 个回答及双裁判账本。历史分数仅属 1.06。

```sh
(cd connectors && uv sync --locked --python 3.12 --managed-python)
./check all
CONFIGURATION=Release bash macOS/build.sh
APP=macOS/.build/Derived/Build/Products/Release/Jarvis.app
connectors/.venv/bin/python connectors/tools/check_research_release.py "$APP"
connectors/.venv/bin/python macOS/Tools/check-dream-mcp.py "$APP/Contents/MacOS/Jarvis"
bash macOS/Tools/check-assistant.sh
bash macOS/Tools/check-memory-chat.sh
connectors/.venv/bin/python macOS/Tools/check-memory-tools.py
connectors/.venv/bin/python -B -m unittest discover -s e2e-sandbox/tests
REPORT=$(mktemp -d)
(cd e2e-sandbox && JARVIS_SANDBOX_SIGNING=adhoc ./sandbox test all --strict --repeat 2 --release-app "../$APP" --report-dir "$REPORT")
python3 -B e2e-sandbox/e2e/verify_report.py "$REPORT" --full --repeat 2
connectors/.venv/bin/python benchmarks/plan_a/replay.py
connectors/.venv/bin/python benchmarks/plan_a/replay.py --seed 96731
# 持有冻结缓存时使用只读目录，脚本校验原始 LOCK.json
connectors/.venv/bin/python benchmarks/plan_a/replay.py --cache "$FROZEN_CACHE"
```
