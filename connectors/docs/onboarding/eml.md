# 本地 EML 邮件接入页

[总览](../../CONNECTORS.md) · [实现](../../jarvis_connectors/mail.py)

## 用户操作与权限

以下命令从项目 `connectors` 目录运行。首次准备 Python 3.11+ 和 uv 后执行 `uv sync --locked`。下文 `jarvis-connect` 指 `.venv/bin/jarvis-connect`。

先从邮件客户端导出要导入的 `.eml`。在 Mac 客户端的「本地邮件」中选择并确认一个文件，核对最近成功时间。桌面端默认配置一次导入一封。按目录批量导入或保留独立快照可用下方命令。

仅允许 MemoraX Work 读取所选文件或目录。解析邮件时会读取附件字节，保存正文、收发信息和附件名称。无需邮箱账号、服务器、令牌、网络、Apple 邮件自动化或完全磁盘访问权限。若文件不可读，先核对选择的路径及系统文件访问许可。

## 命令行导入与核验

1. 在导入前展示选择范围。目录模式仅读取该层匹配 *.eml 的文件，按文件修改时间从新到旧选择。不要把文件修改时间当作发信时间。
2. 测试命令为 `jarvis-connect sync eml --profile archive --path "/path/to/mail" --limit 20`。导入后运行 `jarvis-connect search eml --profile archive --limit 3` 验证标题、发件人与正文。
3. 同一 profile 继续使用同一路径，移动归档后使用新 profile。文件内容的 SHA-256 作为 ID。正文优先纯文本，其次解析 HTML。没有可用正文时显示内容不完整。
4. 此来源没有登录和退出流程。移除本地快照前单独确认，原始邮件由用户保管。

**开发注意**　当前为快照导入，不监视目录变化。不支持直接导入 MBOX、PST 或压缩包。目录为空、读取失败、路径改变、缺失邮件日期要分开提示。导入结果可能有隐私信息，不在日志打印正文。
