# 接入远程 Codex

在远端使用自己的系统账号，先通过可信渠道核对 SSH 主机指纹，确认系统 SSH 已记录主机密钥，且可免交互登录。读取器需要 Python 3.9 或更新版本及 SQLite。只同步历史无需安装守护进程，也无需向 Mac 提供远端模型密钥。远端账号应有权读取所选的 Codex 数据目录。

## 选择目录

| 用途 | 示例 |
| --- | --- |
| 默认数据根目录 | `~/.codex` |
| Linux | `/home/<user>/.codex`、`/root/.codex` |
| macOS | `/Users/<user>/.codex` |
| 自定义配置 | `/data/dev/codex-profile`、`/data/研发 团队/个人配置` |
| 远端环境变量 | `$CODEX_HOME` |
| 会话日志 | `~/.codex/sessions/2026/12/26/rollout-*.jsonl` |
| 已归档会话 | `~/.codex/archived_sessions/` |
| Work 项目目录 | `/srv/projects/demo` |

在连接器中填写数据根目录。Work 的项目目录用于运行命令。若选择环境变量，非交互 SSH 必须能读到它。路径错误或账号变化时同步会停止，不会改用其他目录。压缩日志需要 Python 3.14 的 `compression.zstd` 或远端已有的 `zstd` 命令。

## 首次同步

在 `connectors` 目录执行下列命令。将 `lab` 换成稳定的服务器 ID，将 `my-lab` 换成已核对的 SSH 别名。每个账号和数据根目录使用独立 ID。可另行指定 `--ssh-port`、`--ssh-user`、`--identity-file`、`--proxy-jump`。

```sh
.venv/bin/python -m jarvis_connectors.codex_remote add --server-id lab --ssh-host my-lab --codex-dir '/data/研发 团队/个人配置'
.venv/bin/python -m jarvis_connectors.codex_remote list-servers
.venv/bin/python -m jarvis_connectors.codex_remote probe --server-id lab
.venv/bin/python -m jarvis_connectors.codex_remote sync --server-id lab
.venv/bin/python -m jarvis_connectors.codex_remote status --server-id lab
```

`probe` 返回解析后的目录和计数。核对后再运行 `sync`。仅在同意启动远端 Codex 服务时为这两条命令添加 `--app-server`。它会启动短时 App Server，可能更新 Codex 自己的运行索引。读取历史不会恢复线程、发起对话或请求模型推理。`sync-all` 逐台同步已启用的服务器，单台离线不影响其他主机。周期性运行由宿主调度。

## 离线查询与显式下载

```sh
.venv/bin/python -m jarvis_connectors.codex_remote threads --server-id lab
.venv/bin/python -m jarvis_connectors.codex_remote search --server-id lab --query '设计'
.venv/bin/python -m jarvis_connectors.codex_remote messages --server-id lab --thread-id THREAD_ID
.venv/bin/python -m jarvis_connectors.codex_remote files --server-id lab --thread-id THREAD_ID
.venv/bin/python -m jarvis_connectors.codex_remote fetch-file --server-id lab --ref-id REF_ID --dest-path ./download.pdf
```

前四条命令只读本机缓存，可用 `--limit` 和 `--offset` 翻页。最后一条需要联网，核验远端绑定与文件版本后才创建新文件。已有文件不会被覆盖。路径、附件名和消息可能含隐私信息，请妥善保管输出。自动脱敏只能识别部分常见密钥格式。

`partial` 表示有索引条目缺少可读正文，`unavailable` 给出本次缺失的会话数。已缓存的历史保留，其他可读会话照常刷新。

`host_offline` 时可继续查询上次成功同步的记录。核对主机身份后重试。使用 `forget --server-id lab --confirm` 清除本机缓存并重置绑定，或用 `remove --server-id lab --confirm` 连同本机订阅一起删除。两个操作均保留远端原件和已手动下载的文件。
