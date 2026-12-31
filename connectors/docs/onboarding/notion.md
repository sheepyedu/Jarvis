# Notion 接入页

[总览](../../CONNECTORS.md) · [实现](../../jarvis_connectors/notion.py) · [本地授权表单](../../jarvis_connectors/auth.py)

## 用户操作与权限

以下命令从项目 `connectors` 目录运行。首次准备 Python 3.11+ 和 uv 后执行 `uv sync --locked`。下文 `jarvis-connect` 指 `.venv/bin/jarvis-connect`。

在目标工作区创建内部集成或请管理员协助，向该集成开放指定页面。在本机表单填写令牌并选择同步页数。不要向聊天窗口发送令牌。探索版尚未提供公开集成 OAuth。

**授权对象**　Notion 中专供 MemoraX Work 使用的内部集成。仅开启读取内容（Read content），并检查其可访问的页面及下级页面。无需更新、插入、评论、用户资料或 Mac 完全磁盘访问权限。令牌保存在本机钥匙串。限制同步页数不会缩减集成的授权范围。

下例用 `research` 演示独立配置。若要在 Mac 客户端查看默认配置，请在各命令中省略 `--profile research`。

1. 在目标工作区配置集成的内容读取权限，选一个测试页面开放给该集成。确认子页面可能跟随上级授权。
2. 运行 `jarvis-connect login notion --form --profile research`，只在本机临时表单输入令牌。保存表示连接身份已通过检查，并且令牌已进入本机钥匙串，仍需测试具体页面。
3. 用 `jarvis-connect sync notion --profile research --limit 20` 检验远程授权。若结果为空，请核对工作区、共享页面和过滤条件。用 `jarvis-connect search notion --profile research --limit 3` 复核标题和来源链接。
4. 断开用 `jarvis-connect disconnect notion --profile research`。需要在服务端撤销访问时，在 Notion 移除集成权限或吊销令牌。

**开发注意**　以集成身份 ID 校验账号。按最近编辑排序，复用未更新的完整页面，保存 Markdown 和部分属性。partial 表示截断或存在未知块，界面必须提示内容不完整。正文可能含敏感链接，不应写入日志。此模块没有实现页面写回或附件归档。

## 探索版和发行版的区别

- 本机可按[官方开发者门户](https://www.notion.so/profile/integrations) → 开发者连接 → 新连接 → API 令牌 → 目标工作区创建内部连接。关闭更新、插入、评论、代理和用户资料权限，仅勾选读取内容，再在“内容访问权限”选择一页。名称带 Read Only 不会自动关掉写权限。令牌的整个有效期内都应保持范围最小。
- 探索版的 `--form` 输出本机一次性 URL，打开后粘贴令牌，授权表单仅绑定 127.0.0.1，空闲等待上限约 8 分钟。先调用 /users/me 验证身份。页面可见性用 `jarvis-connect probe notion` 再检查。新共享的页面可能需要等待索引。也可以直接使用终端隐藏输入。
- 读取采用固定版本 2026-03-11 的 [Search](https://developers.notion.com/reference/post-search) 和 [Markdown 接口](https://developers.notion.com/reference/retrieve-page-markdown)，仅抓取返回的 page。搜索结果不是工作区完整清单。当前不枚举数据库全部行、不拉评论、不递归补全部分页面。
- 发行版应由 MemoraX Work 注册[多工作区 OAuth 连接](https://developers.notion.com/guides/get-started/authorization)，仅申请读取。终端用户点击“连接 Notion”、在官网选择工作区和页面、批准并回到应用，无需创建集成或输入 token。服务端用一次性 state 绑定请求、核对 HTTPS 回调、保管客户端密钥并交换授权码。按工作区和安装身份隔离刷新令牌，轮换时原子保存。原生端只接收一次性交接码，避免把长期凭据置于 URL。此层待开发，现有 Notion(token) 可复用。断开时先移除连接共享或撤销，再提供本地清理选项。

宿主接口与错误处理
