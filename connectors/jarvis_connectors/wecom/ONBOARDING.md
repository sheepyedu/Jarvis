# 企业微信 · WeCom

[中文操作指南](../../../macOS/Resources/SourceGuides/wecom/zh-Hans-human.md) · [English](../../../macOS/Resources/SourceGuides/wecom/en-human.md)

## 用户操作与权限

1. 在 MemoraX Work「连接器 → 可使用」中打开「企业微信」，点击「企业微信扫码」。个人电脑无需预装 Node、npm、插件或企业微信桌面版。
2. 使用企业微信手机端扫码，核对企业、机器人和请求的授权，按组织要求完成确认。二维码 5 分钟内有效。企业策略不允许时，由用户联系管理员。浏览器管理后台的登录态不会自动授权。
3. 选择范围。建议先保留默认「待办」，授权和试读正常后再选其他项。点击「连接并同步」，打开「最近的本机记录」核对时间与样本。空结果表示调用成功且时间窗没有记录，不代表已拉到某条内容。
4. 默认在 MemoraX Work 运行期间每 20 分钟刷新，可改为手动。成功同步的快照覆盖上次的范围；缩小范围后旧行不再可见。开关「用于 MemoraX Work」控制哪些数据可用于检索和 Dreaming。私有信息可能发送给所选模型，启用前请确认组织政策。
5. 更换组织或机器人前先「断开」，删除本机授权目录、快照及回执，再在手机上撤销不再需要的机器人权限。断开不删除已生成的记忆。

## 实际范围

| 范围 | 只读方法 | 快照内容 |
| --- | --- | --- |
| 待办 | todo list | 最近 30 个自然日创建的进行中、已完成待办，包含标题、说明、状态与截止时间 |
| 日程 | calendar schedules list | 前 21 天、今天及后 7 天的日程安排，不证明实际出席 |
| 会议 | meeting list | 同一时间窗内用户创建、参与的会议安排。按服务返回的实例处理，不推算周期会议，不下载录音 |
| 文档索引 | identity whoami、doc search | 近 30 天访问的文档名称、文档类型、修改时间及去掉查询参数的可信链接，无正文 |
| 机器人会话 | message aibot sessions list | 与机器人近期交互的会话名称及最后活动时间，无聊天消息正文 |

本连接器不会读取个人微信、员工之间的任意历史聊天或浏览器凭据，也不发送消息。企业会话内容存档是单独的服务，不在该授权范围。

## 存储与边界

- 使用 [WeCom 官方 CLI](https://github.com/WecomTeam/wecom-cli/tree/e65c6a0) 发布的 [macOS arm64 版本](https://www.npmjs.com/package/@wecom/cli-darwin-arm64/v/1.3.6)，版本 1.3.6，MIT 授权。归档 SHA-256 为 `2c35b1e143c8e42d40d081ab095aa8d0e3ea23a8c6edc618eccfad05e405b99a`，程序 SHA-256 为 `9cf61b1cae96dc4eb27d83321bcdad7c02fa56f94dc22b1789dbdddfe33f6d86`。预编译客户端[随请求上报调用链进程名](https://github.com/WecomTeam/wecom-cli/blob/e65c6a0/docs/data-collection.md)。
- 构建器从 vendor 内固定 tarball 解出官方可执行文件与 MIT 许可，校验归档、程序摘要和签名。运行时仅执行包内固定路径，禁用从用户 PATH 查找可执行文件，不继承外部 CLI 令牌。MemoraX Work 不需要获取或输出原始 Secret。
- 官方工具通过专属 WECOM_CLI_CONFIG_DIR 在 `~/Library/Application Support/Jarvis/wecom/authorization/` 保存凭据。此目录包含加密材料与本地密钥副本，仅当前用户可访问。请勿上传日志、二维码或此目录，勿挑选其中的文件单独发送给技术支持。
- 成功后在同级 `snapshot.sqlite3` 保存事件与机器人身份摘要，`receipt.json` 保存所选范围、条数和成功时间。按来源、机器人、对象 ID 及周期实例去重。首次与完成前重新检验授权对象。单项请求失败、分页循环、隐私过滤不可用或账号变化会停止整次发布，保留上个快照，失败状态下禁止模型使用过时快照。
- 授权到期也需先断开，再扫码。缺少权限时取消对应项目重试。范围变更失败后，选项和后续同步沿用上次成功的范围。如需暂停，请关闭「用于 MemoraX Work」。单项最多 20 页；服务端仍有下一页时本次同步会失败并保留旧数据。客户端总读取时间上限 125 秒。

## 验收

从项目根目录执行 `connectors/.venv/bin/python -B -m pytest -q connectors/tests/test_wecom.py` 和 `bash macOS/Tools/check-wecom.sh`。后者在一次性应用内替换测试 CLI，运行真实的 Swift → Python → SQLite → Dreaming 路径。授权成功的样本需要用户本人扫码复核，网络探测或离线测试均不能代表已绑定。
