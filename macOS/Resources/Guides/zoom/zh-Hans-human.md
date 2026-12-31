# Zoom

可以直接读取 Mac 上的 Zoom 录制资料，也可以授权查看本人主持的云端会议安排。只用本地文件时，完成第 1 至 3 步即可。只接入云端时，从第 4 步开始。

## 用户操作

1. 在 Zoom 桌面应用里，打开设置里的录制选项，查看本地录制的保存位置。等会议文件转换完成，在访达核对需要的聊天、字幕或录制文件。

2. 在 MemoraX Work 里，打开「连接器 → Zoom」，检查自动找到的 `~/Documents/Zoom` 和文件数。若与实际位置一致，点「连接并同步」并确认。

![核对本地录制目录](../../GuideImages/zoom/local.png)

3. 在 MemoraX Work 里，录制另存时，点「设置连接 → 录制目录 → 修改目录」。选 Zoom 的专用文件夹，点「同步此目录」，核对后点「确认」。

4. 在 Zoom App Marketplace 网页上，按下方权限说明准备公开客户端编号。

5. 在 MemoraX Work 里，点「连接器 → Zoom → 设置连接 → 云端」，把公开客户端编号填入 Zoom OAuth Client ID，点「在浏览器授权」。

![设置云端会议范围](../../GuideImages/zoom/cloud.png)

6. 在 Zoom 登录网页上，登录要使用的账号，核对应用和访问范围后允许授权。浏览器回到本机页面时，返回 MemoraX Work 查看保存结果。

7. 在 MemoraX Work 里，选择要同步的最近 1 到 30 天。想读取云端聊天时，再勾选「包含 Team Chat」。

8. 在 MemoraX Work 里，点「同步」，核对范围后点「确认」。完成后点「检查后台授权」，检查下次同步时 MemoraX Work 能否从这台 Mac 的钥匙串取到授权。

## 需要的权限

1. 在 Mac 的文件访问弹窗里，本地方式只需核对文件夹并允许 MemoraX Work 读取。下面几步供配置云端应用的人使用。

2. 在 Zoom App Marketplace 网页上，从 Develop → Build App 创建 General App，选择用户管理的应用。若账号受到组织限制，请管理员完成配置。

3. 在应用的 OAuth 设置页，启用 Use Public Client OAuth 和 PKCE。将回调地址设为 `http://127.0.0.1:56329/zoom/callback`，把同一地址加入允许列表，复制 Public Client ID。

4. 在应用的 Scopes 页，加入 `user:read:user` 和 `meeting:read:list_meetings`。需要读取聊天时还要申请 `team_chat:read:list_user_sessions` 与 `team_chat:read:list_user_messages`。保存并按组织要求完成审批。

## 读取范围

本地包括已导出的会议聊天、字幕和录制文件信息。云端范围包括本人主持的会议安排。授权页若列出 Team Chat，卡片开关只控制这次同步的内容。

## 确认结果

在 MemoraX Work 里，查看「最近同步 · 本地或云端」，这里显示两种方式中最近一次成功的时间。云端登录失败时，请核对 Public Client ID、回调地址和组织审批状态。

在 MemoraX Work 里，默认每 20 分钟同步一次。点卡片上的间隔可调整时间。想自己决定何时更新，可以改选「按需同步」。已有设置会保留。
