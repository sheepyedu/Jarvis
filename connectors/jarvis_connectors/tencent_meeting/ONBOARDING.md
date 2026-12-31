# 在 MemoraX Work 接入腾讯会议

[总览](../../CONNECTORS.md) · [实现](__init__.py) · 开发与验收

## 用户操作与权限

1. 打开连接器后自动检查 ~/Documents/TencentMeeting，核对文件数量后即可连接并同步。更换位置时点「设置连接 → 修改目录」，选定专用录制目录，点「同步此目录」。同步成功后会记住该位置，离线时不会改读其他目录。目录下所有 MP4 都会被视为候选，避免选择整个文稿目录。若系统提示，允许读取所选目录即可。
2. 可单独选择关联 Apple 日历和「MemoraX Work 连接器」下的应用使用。日历的系统授权由日历读取器处理，应用使用的授权在 MemoraX Work 连接器中处理。两项都只查询已有 default 快照，腾讯会议不会刷新上游或另行申请系统权限。先核对两个快照各自的更新时间及排除项。
3. 先预览类型和数量，再选择保存到本机。录制只保存时间、时长、大小和用于去重的摘要。邀约会保存经处理的标题。本地录制支持按需或定时同步。无需手机号、会议密码、短信验证码、Cookie 或额外的系统完全磁盘访问。
4. 要核对本人参会时间，可以另行选择腾讯会议导出的 Excel 参会名单。每次选择同一显示名的所有报表，输入本人在报表中的准确显示名。名字重复、未找到或字段无法识别时，MemoraX Work 会停止本次导入。请自行核对该行确实是本人，昵称匹配无法验证身份。其他人的行只在本机查找时经过内存，不写入快照。

**可选报表仅需所选文件的读取权限。** 导入报表可独立进行，无需录制目录。两种模式均不要求麦克风、摄像头、屏幕录制或腾讯会议云端账号授权。

桌面端可刷新默认录制目录，首次选择范围和导入报表可按开发手册操作。运行 `jarvis-connect tencent-meeting status` 分别核对本地资料和报表的数量及成功时间。录制文件、日历邀请或前台活动都不能单独证明本人到会。

## 首次操作与核验

在项目的 `connectors` 目录选择符合需求的一组命令。先执行 probe 核对数量，再决定是否同步。自选专用目录时将路径替换成实际位置，默认目录可省略 --folder。

```sh
.venv/bin/jarvis-connect tencent-meeting probe --folder "/path/to/TencentMeeting"
.venv/bin/jarvis-connect tencent-meeting sync --folder "/path/to/TencentMeeting"
.venv/bin/jarvis-connect tencent-meeting status
```

需关联上游的 `--usage`、`--calendar` 在 probe 和 sync 时都要传。桌面端只能刷新默认目录，自定义目录继续用命令行刷新。仅报表模式使用下方命令，按提示输入本人的准确显示名。多份报表在两条命令中都要完整重复 --report。

```sh
.venv/bin/jarvis-connect tencent-meeting probe --report "/path/to/attendance.xlsx"
.venv/bin/jarvis-connect tencent-meeting sync --report "/path/to/attendance.xlsx"
.venv/bin/jarvis-connect tencent-meeting status
```

如果提示 confirm_scope_change 或 confirm_snapshot_removal，先确认改变的选项和将移出快照的资料。仅在本人希望替换旧快照时为 sync 追加 --replace。切换资料目录请用新的 --profile。

## 获取个人版可用的参会报表

按[腾讯会议导出参会成员指南](https://meeting.tencent.com/support/topic/1496/index.html)，会议创建者可以在桌面端“全部会议 → 详情 → 已参会”下载，或在官网个人中心的已结束会议中导出。普通参会者需要由创建者提供有权使用的报表。只选择获准处理的文件。当前支持含中文列名的 .xlsx，旧版 .xls 需先另存为 .xlsx。建议将报表置于私人文稿目录，勿放进代码仓库。

首次入会到最后退会之间可能离开过。MemoraX Work 只在报表给出可识别的累计时长时显示时长。没有报表时仍能使用其他来源。

## 停止与清除

未安装后台服务。不再执行同步即停止读取。清除时分别确认本地记录和报表两个范围。仅清除对应 MemoraX Work 快照，录制、报表原件、日历和应用记录保持不变。派生内容由宿主另行清理。本机 SQLite 没有独立的数据库加密。
