# GitHub

把指定 GitHub 仓库的提交、议题、拉取请求和评审记录带进复盘。默认使用 Fine-grained 访问令牌即可直接连接。

## 用户操作

1. 在 MemoraX Work 里，打开「连接器 → GitHub → 设置连接」。选「访问令牌」，点「前往服务商」。浏览器会打开 GitHub 的令牌设置页面。

2. 在 GitHub 网页上，登录后点头像，进入 Settings → Developer settings → Personal access tokens → Fine-grained tokens，点 Generate new token。

3. 在令牌创建页，给令牌起一个容易辨认的名称，选择过期时间。Resource owner 选仓库所属的个人或组织。

4. 在令牌创建页，找到 Repository access，选 Only select repositories，逐个添加目标仓库。按下方说明设置只读权限，核对后点 Generate token，复制新生成的令牌。

5. 在 MemoraX Work 里，把令牌粘贴到 GitHub personal access token 输入框，点「验证并保存」。令牌和密码一样，请只在专用输入框里使用。

![在令牌页验证账号](../../GuideImages/github/token.png)

6. 在 MemoraX Work 里，点「读取范围」。若已出现列表，直接确认显示的是刚才登录的账号。搜索「所有者/仓库名」，核对后勾选。

![核对账号，选择仓库](../../GuideImages/github/repositories.png)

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
