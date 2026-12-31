# 远程 Codex · Agent

- id · `codex-remote`
- cwd · `~`
- 源码参考（运行时无需此文件） · `jarvis_connectors/codex_remote/ONBOARDING.md`
- 数据 · 通过 SSH 增量拉取远程 Codex 纯文本对话并保留文件位置引用。

## 用户操作

1. 在 MemoraX Work 里，先在「设置 → 远程服务器」导入 SSH 别名或填写主机信息，核对主机指纹并开启「同步远程 Codex」。

2. 在 MemoraX Work 里，打开「连接器 → 远程 Codex」，选择服务器并确认远端 Codex 数据目录（默认 `~/.codex`，或填写自定义路径如 `/data/dev/codex-profile`）。

3. 在 MemoraX Work 里，点「探测目录」核对解析出的路径和可读会话数，确认无误后点「立即同步」。启用本地隐私过滤器时，内容会先经过滤再入库。

4. 在 MemoraX Work 里，回到首页，按项目名、日期或讨论内容检索远程对话。需要查看远端文件时再按需点击获取。

## 命令行补充

每台远端服务器需具备已核对主机指纹的非交互 SSH 登录权限及 Python 3 与 SQLite。只读同步无需在远端安装守护进程，也不向 Mac 上传远端凭据。

## 需要的权限

仅需用户明确授权的 SSH 别名及远端 Codex 数据目录读取权限。若开启本地隐私过滤器，同步结果先经过回环过滤器再入库，不会跳过过滤。

## 执行流程

所有命令直接使用已安装的 MemoraX Work.app，无需工程或 Python。将占位符替换为用户确认的服务器 ID、SSH 别名和远端目录。

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli codex-remote probe --server-id SERVER_ID
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli codex-remote sync-all
```

## 验收

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli codex-remote status --server-id SERVER_ID
```

核对解析后的远端路径、最近成功时间、线程与消息计数。离线时保留已有缓存，不清空历史。

## 异常处理与交接

1. 主机指纹变化或目录不可读时立即停止写入，保留旧缓存并提示用户复核。

2. 过滤器未启动或超时时保持暂停状态，不直接保存未过滤原文。

3. 禁止在日志中输出密钥、路径敏感细节或原始对话正文。
