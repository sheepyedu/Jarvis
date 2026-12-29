# Codex Dreaming Agent

独立 Python 包，导入名为 `dreaming`。一次任务绑定一个授权范围。Jarvis 提供可见的事件、原始材料和模型，Agent 通过受限工具调查证据、修订记忆、给前台提供下一步建议。调度、鉴权和持久化由宿主负责。

建议先跑 [跨任务示例](examples/codex_roundtrip.py)。它让一个真实 Codex 线程把“以后周报固定写三条要点”保存为笔记和用户偏好，然后在另一个任务中重新核验原文并召回偏好。把 `completion`、`archive` 和 `MemoryStore` 换成 Jarvis 对应实现即可接入这条路径。

## 运行

使用 Python 3.11 至 3.13。基础依赖为 Pydantic、jsonschema、httpx 和 aiohttp。下面两个示例都只用合成数据，无需密钥。

```sh
python -m venv .venv
source .venv/bin/activate
python -m pip install .
python examples/offline.py

# 这一项需要 PATH 上有支持动态工具与权限配置的 codex app-server
python examples/codex_roundtrip.py
```

[offline.py](examples/offline.py) 直接调用 Agent 工具，可在没有 Codex CLI 的机器上验证用户更正、分段保留、跨线程凭证隔离和旧建议过期。真正执行模型反思需要 Codex CLI。开发测试可用下列命令，MCP 是可选依赖。

```sh
python -m pip install -e '.[test,mcp]'
python -m pytest -q
DREAMING_TEST_CODEX=1 python -m pytest -q
```

最后一行额外启动本机 Codex 进程，使用固定的本地模型回复，覆盖单次反思、连续反思和 Wiki 研究。本次验证环境为 Python 3.12 和 codex-cli 0.180.0-alpha.5.1。

## Jarvis 接入顺序

1. **冻结输入**。创建 `Scope(project_id, user_id, industry=None, track=None)` 和 `TaskSnapshot(scope, task_id, revision, events)`。由宿主完成脱敏、角色认证和授权。可直接传 `TraceEvent("user", text)` 等事件，也可用 `TaskSnapshot.from_items` 冻结 [Responses 事件](src/dreaming/events.py)。工具输出里的角色前缀不具备用户身份。任务中只能追加事件，改写历史、变更范围或目标时关闭旧 Harness 并重新绑定。
2. **绑定模型**。`ModelSettings(model=..., completion=...)` 接受异步回调，输入是含 messages、tools 的非流式 Chat Completions 请求。返回同名 model、choices、usage，结构见跨任务示例。Jarvis 可在回调里转换供应商参数。也可单独传 `api_key` 并指定 `base_url` 使用原 Ark 适配器，默认向火山方舟的 `/api/v3/chat/completions` 发送请求。两种配置互斥。模型会看到授权材料，接入时只使用获准的网关。
3. **启动反思**。单次用 `await reflect_task(settings, store, snapshot)`，接收建议后取 `suggestion.for_next_step(current)` 验证时效。连续任务用下面的模式。宿主在前台决策点消费一次建议，迟到、已取走或对应旧前缀的建议会被丢弃。`wait_idle()` 仅用于测试回放。
4. **离线整理**。`await consolidate(settings, store, snapshot, archive=archive)` 会先核对用户原话，再在一次事务里提交 L2 笔记和 L3 变更。偏好、画像必须引用本任务真实用户事件。技能和经验也要有读过的 L1 证据。允许不写入任何内容。该入口不生成前台建议。

```python
from dreaming import TaskHarness

async def run_task(settings, store, archive, snapshots, decide):
    harness = TaskHarness(settings, store, archive=archive)
    try:
        async for snapshot in snapshots:
            harness.observe(snapshot)
            ctx = harness.context(snapshot)
            packet = await ctx.build_context("周报格式", budget=16000, limit=20, progressive=True)
            hint = harness.before_step(snapshot)
            await decide(snapshot, packet, hint)
    finally:
        await harness.close()
```

`packet` 和 `hint` 都是待核实的数据。由前台决定是否采纳。`context()` 可单独调用，组装本身不触发模型推理。

## 宿主接口和数据边界

| 接口 | 接入约定 |
| --- | --- |
| [Store / Transaction](src/dreaming/store.py) | `MemoryStore` 是单进程、单事件循环的内存参考实现，重启清空。生产实现按完整 Scope 隔离。按预期版本写入、保留修订历史、冲突整批回滚。遇到 `StorageConflictError` 后重新读取当前状态。 |
| `archive(scope, ref)` | 异步返回获准读取的精确版本 L1 原文。无权限或版本失效返回 `None`。跨任务召回和旧证据重开需要此接口。授权变化时宿主还应取消受影响的在途任务，弃用旧快照。 |
| [显式更正](src/dreaming/context/directives.py) | 宿主确认用户明确意图后，在写入 L1 的事务中调用 `await index_user_event(tx, snapshot, slot, index, sequence, withdrawn=False)`。按来源顺序编号，撤回传 `withdrawn=True`。仅保存指针、摘要和顺序，覆盖同槽旧偏好。 |
| [检索回调](src/dreaming/context/search.py) | 可传 `harness.context(snapshot, search=MemorySearch(scope, retrieve))`。异步 `retrieve(scope, query, limit)` 按宿主排序返回 `RawHit(key, text, version, kind)`，kind 取 `raw` 或 `chunk`。每次检索和展开都由宿主校验用户、范围、文档白名单与版本。 |
| [前台上下文](src/dreaming/context/manager.py) | 工作记忆、显式更正、L2、L3 与原始检索按预算组装。检查 `degraded`、`limited`、`coverage`。用 `ctx.build_context(cursor=packet["next_cursor"])` 继续翻页，按 `expand_via` 和 `next_offset` 展开截断内容。候选集变化后重新查询。 |
| [可选 MCP](src/dreaming/agent/mcp.py) | 每个已授权任务创建独立 `create_server(ctx.memory, context=ctx)`，暴露只读召回和证据工具。额外传入 `live=harness` 时会增加一次性取走建议的工具，须绑定当前 observe 检查点。 |

## 文档研究

[Wiki 入口](src/dreaming/wiki/pipeline.py) 每次处理一个授权范围。`docs` 为文档 ID 到有序 [EvidenceChunk](src/dreaming/wiki/evidence.py) 列表的映射。宿主先按原文字符区间调用 `chunk.verify_original(original)`。下面展示内存版的初始化和提交，`pages` 为已发布的 WikiPage 序列，首次使用时传空元组。

```python
from uuid import uuid4
from dreaming.wiki.pipeline import research

async def update_wiki(settings, store, scope, docs, pages=()):
    await store.set_library(scope, [c for group in docs.values() for c in group], pages)
    changes = await research(settings, store, scope, uuid4(), docs, existing=pages)
    await store.commit_wiki(scope, changes)
    return store.wiki_pages(scope)
```

- `set_library` 替换该范围的完整授权基线。增量研究用 `focus` 指定变更文档。`research` 返回待提交的页面、笔记、证据和覆盖区间。提交时需再次核验权限、引用、链接及版本。生产端可参照 `MemoryStore.commit_wiki`。
- 可传 `fast` 对接现有检索，或用 [LibrarySearch](src/dreaming/wiki/fast.py) 组合稠密、稀疏召回与重排。超过 430 份焦点文档时进入规划、分批、追查、终审。`save_checkpoint` 接收阶段快照，恢复用相同任务 UUID 和输入传回可信 `checkpoint`。检查点包含私有材料，只能在相同授权范围内保存。
- 传 `snapshot` 可联合研究任务与文档。两个上下文共享笔记和覆盖进度，各自重新取得原文凭证。单次 [DreamingLead](src/dreaming/agent/lead.py) 默认最多 48 次工具调用、355000 个读取字符，混合研究首段最多分配 45%。大库后续阶段各有独立预算。
- 独立版 `research` 默认用只读文档工具，任务及混合模式禁用 Shell。纯文档模式可显式传 `shell=True` 启用原有只读 Bash。需本机 rg、Bash、Python 3 和可用的只读沙箱，或设置 `DREAMING_CODEX_SHELL_IMAGE` 指向可信本地容器镜像。用 `python -c 'from dreaming.agent.sandbox import main; main()'` 自检。隔离失败时拒绝启动 Shell。

## 提交范围

以 `c6c62c5a8` 至 `9263b1631` 的 13 次提交为依据，按最终版本提取。四份原始提示词随包安装。下表说明哪些部分能在独立 Agent 内执行。

| 提交 | 对应范围 |
| --- | --- |
| `c6c62c5a8`、`b730ddb57` | Codex 线程、SeedBridge、动态工具、权限和预算、文档研究与共享运行时 |
| `dd56b3636`、`f3a60cea9` | 保留 Agent 所需的事件输入、原文核对和 Wiki 引用。旧会话转录导入和平台原文加载由宿主负责 |
| `2a24a80ca`、`9f05207f5` | 对话聚类、队列及作业进度属于平台，独立包不引入这些服务 |
| `d84097871`、`b14376050`、`d4b0e9b09` | L2 分段修订、实时反思、只读召回、用户原话预读及补读 |
| `664e1a81c` | L3 整理、显式更正与撤回 |
| `b3e6674b6`、`0ab341601`、`9263b1631` | L4 上下文组装、候选分页、证据展开、稳定首屏和多样性补充 |

已知边界沿用该版本行为。旧 L3 记录的来源失去访问权限时，`search_learnings` 会隐藏它。`save_learning` 要求先读到旧版本，因此即使有新证据也不能直接覆盖同一 slot。可在 [回归测试](tests/test_consolidate.py) 中查看这个情形。
