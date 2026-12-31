# Notion

把指定 Notion 页面的内容交给 MemoraX Work 整理。你在 Notion 里选哪些页面分享给这个连接，就决定了 MemoraX Work 能读到哪些资料。

## 用户操作

1. 在 Notion 开发者网页上，用工作区所有者账号登录，先在侧边栏切到目标工作区。打开 Developer connections，点 New connection，填写名称，Authentication method 选 API token，点 Create connection。

2. 在刚创建的连接页面，打开 Configuration，在 Capabilities 中保留 Read content，保存设置。

3. 在同一连接的 Content access 页，添加希望 MemoraX Work 读取的页面或数据库，检查它们下面的子页面，再保存。建议先分享一页容易辨认的笔记。

4. 在 Notion 的 Configuration 页，复制这条连接的 API token。请保管好令牌，只在 MemoraX Work 中填写。

5. 在 MemoraX Work 里，打开「连接器 → Notion → 设置连接」，把密钥粘贴到 Integration token，点「验证并保存」。

![验证连接密钥](../../GuideImages/notion/integration.png)

6. 在 MemoraX Work 里，点「同步」，核对范围后点「确认」。完成后点「检查后台授权」，检查下次同步时 MemoraX Work 能否从这台 Mac 的钥匙串取到授权。

## 需要的权限

1. 在 Notion 工作区里，创建连接需要工作区所有者权限。普通成员可以请所有者代为创建，并在自己的 Mac 上通过组织认可的方式配置密钥。

2. 在要共享的 Notion 页面右上角，也可以从「… → 连接」添加这条连接。核对名称和包含的子页面，再确认共享。

## 读取范围

首次默认最多同步 20 项。分享父页面后，其子页面也可被读取。只想整理一份笔记时，直接分享那一页。

## 确认结果

在 MemoraX Work 里，点「完成」回到列表，再打开这项连接。查看「最近成功同步」的时间是否与刚才的操作相符。

在 Notion 里，若有页面缺失，核对连接所在的工作区和 Content access 清单，保存后再回 MemoraX Work 点「同步」。

复盘会记录成功同步时看到的页面版本。相同页面和编辑时间只计一次。两次同步之间已被覆盖的版本无法补回。页面移出同步范围后，下一次成功同步会移除其本地版本记录。

在 MemoraX Work 里，默认每 20 分钟同步一次。点卡片上的间隔可调整时间。想自己决定何时更新，可以改选「按需同步」。已有设置会保留。

在 MemoraX Work 里，关闭「用于 MemoraX Work」可以暂停更新。点「设置连接 → 移除本机凭据」可删除这台 Mac 保存的登录信息，已有副本会保留。要结束服务商的授权，请在账号安全页面撤销对应的连接或专用密码。
