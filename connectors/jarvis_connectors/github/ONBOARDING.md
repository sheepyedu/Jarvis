# GitHub · MemoraX Work 0.995

[连接指南](../../CONNECTORS.md) · 开发手册 · [应用内指南](../../../macOS/Resources/Guides/github/zh-Hans-human.md)

把指定 GitHub 仓库的提交、议题、拉取请求和评审记录带进复盘。默认使用 Fine-grained 访问令牌即可直接连接。

## 用户操作

1. 在 MemoraX Work 里，打开「连接器 → GitHub → 设置连接」。选「访问令牌」，点「前往服务商」。浏览器会打开 GitHub 的令牌设置页面。

2. 在 GitHub 网页上，登录后点头像，进入 Settings → Developer settings → Personal access tokens → Fine-grained tokens，点 Generate new token。

3. 在令牌创建页，给令牌起一个容易辨认的名称，选择过期时间。Resource owner 选仓库所属的个人或组织。

4. 在令牌创建页，找到 Repository access，选 Only select repositories，逐个添加目标仓库。按下方说明设置只读权限，核对后点 Generate token，复制新生成的令牌。

5. 在 MemoraX Work 里，把令牌粘贴到 GitHub personal access token 输入框，点「验证并保存」。令牌和密码一样，请只在专用输入框里使用。

![在令牌页验证账号](../../../macOS/Resources/GuideImages/github/token.png)

6. 在 MemoraX Work 里，点「读取范围」。若已出现列表，直接确认显示的是刚才登录的账号。搜索「所有者/仓库名」，核对后勾选。

![核对账号，选择仓库](../../../macOS/Resources/GuideImages/github/repositories.png)

7. 在 MemoraX Work 里，点「保存并同步」，核对新增和移除的数量，再点「确认」。以后更改范围时，仍要保留的项目也要勾上。移出范围的本地副本可能会被清理。

## 需要的权限

1. 在 GitHub 令牌的 Permissions 区域，添加 Repository permissions。把 Contents、Issues、Pull requests 和 Discussions 设为 Read-only。保留用于识别仓库的 Metadata 读取权限。

2. 在 GitHub 组织页面，如果组织要求单点登录，按提示登录。令牌显示 Pending 时，请等组织所有者批准，再回 MemoraX Work 点「重新读取」。

## 读取范围

首次同步可能读取默认分支的历史活动和目前可见的评论、评审及讨论。令牌授予的 Contents 权限能读取仓库内容，请仔细核对仓库清单。

## 确认结果

在 MemoraX Work 里，点「完成」回到列表，再打开这项连接。查看「最近成功同步」的时间是否与刚才的操作相符。

在 MemoraX Work 里，若看不到私有仓库，先核对仓库所有者，再检查令牌有效期、所选仓库和组织审批状态。

在 MemoraX Work 里，默认每 20 分钟同步一次。点卡片上的间隔可调整时间。想自己决定何时更新，可以改选「按需同步」。已有设置会保留。

## 仅供开发者参考的旧版独立命令行流程

以下为独立命令行的历史用法。应用接入请使用上面的步骤，无需配置开发环境。


使用 Python 3.11+、uv 与 [GitHub 官方 CLI](https://cli.github.com/)。在 connectors 目录执行。

```sh
uv sync --locked
.venv/bin/jarvis-github probe
```

若提示 install_gh，先安装官方 gh。若提示 login_required，执行以下命令并在官方页面完成授权。已有可用登录时跳过 login 和重复 probe，继续运行 discover 核对仓库。

```sh
.venv/bin/jarvis-github login
.venv/bin/jarvis-github probe
.venv/bin/jarvis-github discover
```

若 gh 无法使用系统凭据存储，应先解决存储问题，不要将令牌复制进项目。可查阅 [gh 登录文档](https://cli.github.com/manual/gh_auth_login)。

用实际仓库全名替换示例。可重复传入 --include。仅用户明确选择所有当前仓库时使用 bind --all，可附加 --exclude OWNER/REPO。

```sh
.venv/bin/jarvis-github bind --include OWNER/PROJECT --include TEAM/OTHER
.venv/bin/jarvis-github sync
.venv/bin/jarvis-github status
.venv/bin/jarvis-github repos
.venv/bin/jarvis-github search --repo OWNER/PROJECT --number 12
```

bind 替换完整选择。移出范围的旧记录隐藏且不再更新，仍保存在本地。重新选择时先同步再展示。换账号应使用独立数据目录。探索版命令行使用一个本地默认目录，账号 ID 改变时拒绝混入原库。

## 运行和撤销

- 启用后台时执行 `jarvis-github deploy`。在首次运行结束后用 `jarvis-github check-background` 核对 verified、selected 和 succeeded。Mac 休眠、离线或钥匙串锁定均可能延迟同步。
- `pause` 暂停手动及定时采集，`resume` 重新部署并开启。使用 `sync --full` 可强制核对全部默认分支提交。
- `disconnect` 移除本机绑定和定时任务，已有可见缓存仍可查。不会替其他软件退出共用的 gh 账号。用户若要同时撤销 GitHub CLI 授权，可前往 [GitHub 应用授权设置](https://github.com/settings/applications)，这可能影响其他正在使用 CLI 的工具。
- `purge --confirm` 断开并移除本模块的本地数据库。必须单独确认删除范围。不会删除 GitHub 仓库或清理其他来源的快照、导出和派生记忆。
