# 远程 Codex 与 JarvisRemote

[配置与使用](ONBOARDING.md)

## 历史读取与过滤

`RemoteCodexConnector(home=..., transport=..., filter_fn=...)` 管理独立的 `codex-remote/store.sqlite3`。默认目录位于用户的 `~/Library/Application Support/Jarvis`。缓存目录为 0700，数据库为 0600，启用 SQLite 安全删除。只有 `probe`、`sync`、`sync_all` 和 `fetch_file` 访问远端。调度器每 1,200 秒调用一次 `sync-all`，无需在连接器中启动常驻任务。

- 默认用严格校验主机密钥的系统 SSH 传送独立 Python 读取器。参数按 JSON 编码，不插入远端 shell 命令。状态库与历史库以只读模式打开。仅有 rollout 时也支持可见的用户和助手文字，排除工具、推理、图片、子智能体和重复镜像。
- 显式授权的 App Server 按活动和归档分别列出线程，并沿游标读取轮次和消息项。分页错误中止本次同步。客户端不会把缺页或源目录暂时为空推断为删除。
- 同步使用线程更新时间、日志字节数、纳秒修改时间、最大序号及两分钟回看范围。远端比较正文摘要，仅传回新增或变化的正文。服务器、登录账号与实际目录绑定变更时停止，过期同步不能覆盖重新绑定的订阅。
- 入库前调用 `filter_gate.apply_filter`，来源为 `codex-remote`，作用域为服务器 ID、绑定代次、远端标识和解析路径。记录类型为 `thread`、`message`、`file`。消息 ID 使用 `thread_id/ordinal`，修订号为 `content_hash`。可额外提供逐行谓词 `filter_fn(row) -> bool`，其中 `row["kind"]` 为 `message` 或 `file`。仅明确返回 True 方可保留。已保存的旧记录也重新评估。撤回、写入、游标和成功状态在同一个本地事务中提交。
- 附件仅存 `jarvis-remote://<server_id>/<ref_id>` 和元数据。按需获取时从已绑定目录逐级打开文件描述符，拒绝符号链接，检查大小、修改时间和传输摘要，并拒绝覆盖本地目标。

## 独立远端服务

从仓库根目录运行 `python3 macOS/Resources/JarvisRemote/deploy.py --host my-lab`。首次核验 SSH 目标，后续指定 `--pinned-host-id`。部署器从源码目录或应用资源中的 Connector 取出同一份读取器，连同三个运行时脚本校验并安装。部署回执含私密 Bearer 令牌，只交给调用端保管，不要写入日志。使用 `--local-test-root` 时指定专用空目录，服务仍会在命令结束后继续运行。

守护进程只接受带 Bearer 的回环请求。通过已验证的 SSH 主连接转发端口后，先比较 `GET /v1/identity` 返回的主机和实例 ID、版本、PID。每次重新连接都需核验。部署失败时旧实例继续工作。会话由独立进程托管，成功升级也能通过原会话 ID 找回。未知归属返回 `unverifiable`，仅已确认退出时才有 `exit_code`。

| 接口 | 调用方式 |
| --- | --- |
| `GET /v1/doctor`、`POST /v1/agent/install` | 安装需要原样传回内置命令数组 `plan`、`agent` 和布尔值 `confirmed=true`。进度为 SSE |
| `POST /v1/fs/list` | 传 `path`，返回目录及 Git 信息 |
| `POST /v1/agent/launch`、`POST /v1/pty/start` | 使用稳定的 `operation_id` 和 `cwd`，聊天另传 `agent`，终端可指定 `rows`、`cols`。启动应答丢失后复用原操作 ID |
| `POST /v1/agent/send` | 传 `session_id` 与原生 JSON 包 `message`。客户端负责协议初始化和模型选项 |
| `GET /v1/agent/events`、`GET /v1/pty/output` | 查询参数 `session_id` 及 `after_seq` 或 `offset`。默认返回 JSON。使用 `Accept: text/event-stream` 持续接收。PTY 使用 Base64 的 `data` 和绝对字节位置 `next_offset`，超过 2 MiB 时检查 `truncated` |
| `POST /v1/pty/input`、`POST /v1/pty/resize` | 传会话 ID 及 Base64 的 `data` 或 `rows`、`cols` |
| `GET /v1/{agent,pty}/list`、`POST /v1/{agent,pty}/stop` | 列表含存活判定。停止请求入队，实际退出由托管进程确认 |
| `POST /v1/codex/scan`、`POST /v1/codex/messages` | 传 `codex_home`，正文另传 `thread_id`，可选 `after` 和明确授权的 `app_server=true` |

聊天仅在传入 `peer` 时注入协作工具。该对象只含 `bridge_url`、`token`、`group_id` 和 `jarvis_session_id`。反向隧道端点须为数值回环地址。桥接方须逐次校验令牌、组成员资格及撤销状态。工具仅开放组消息、回执和公告板。智能体和终端仍以远端系统用户的权限运行，请使用独立可信账号。

## 离线验收

从仓库根目录执行 `(cd connectors && .venv/bin/python -m pytest -q tests/test_codex_remote.py)` 和 `python3 macOS/Tools/check-jarvis-remote.py`。测试使用临时目录、真实 PTY、模拟智能体、模拟安装命令和本地回环桥接，不接触真实服务器、模型或用户历史。
