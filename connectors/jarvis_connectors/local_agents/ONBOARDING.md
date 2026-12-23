# 首次连接与查询

[连接指南](../../CONNECTORS.md) · 开发与验收

用户在「连接器 → 可使用」单独选择 Orca、Claude 或 Antigravity。在「同步与权限 → 后台同步」单独勾选。旧版 local_agents 计划保留原范围，重新保存时将它拆成各应用的独立条目。需要源应用已在该用户目录产生本地记录，产品只需获得相应文件读取权限，不收密码、密钥或验证码。路径本身可能含私人信息。

在 connectors 目录下操作。下文的 claude 也可换成 orca 或 antigravity。

```sh
.venv/bin/jarvis-connect claude probe
.venv/bin/jarvis-connect claude sync
.venv/bin/jarvis-connect claude status
.venv/bin/jarvis-connect claude list --limit 10
.venv/bin/jarvis-connect claude read '<会话 ID>' --limit 5 --chars 1000
```

单项 probe 与 sync 只访问指定的应用。只有显式的 local-agents sync 会扫描全部三项。list 默认显示有读取入口的候选，--all 包括元数据项，--project 过滤工作目录，目录未知时匹配文件路径。read 按需输出原处文本，终端滚动历史可能保留正文。使用 next 的值继续 --after，null 表示没有下一页。保持会话和 --via 相同，历史变动后从头确认。长消息使用 --limit 1 --after <position减一> --skip-chars <next_char> 续读。每页最多 50 条，每条最多 4,000 字符。

- 在「连接器 → 同步与权限 → 后台同步」核对完整列表后保存，每 20 分钟刷新一次。取消勾选一个应用，不会停用其他已选任务。
- 原先可用的来源消失时请检查安装路径、权限与版本。失败会保留旧索引，旧路径可能失效。
- forget --confirm 清除这个组合的本机索引并停止调度。原始会话、Codex 的独立索引及其他来源不受影响。清理前确认三个入口的作用范围。
