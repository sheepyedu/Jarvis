# Slack

读取你授权的一个频道中的历史文字消息。

来自第三方的连接器。请核对发布者和读取范围，避免泄露个人信息。

## 操作步骤

![Slack](../../GuideImages/slack/zh-Hans.svg)

1. Slack · 打开 https://api.slack.com/apps 新建应用，选定工作区。

2. Slack · 在 OAuth & Permissions 里为公开频道添加 channels:history，私有频道用 groups:history，单聊或多人私聊分别用 im:history 或 mpim:history。只选需要的权限。

3. Slack · 安装到工作区，把应用加入目标频道，复制频道链接和 OAuth Token。

4. MemoraX Work · 粘贴频道链接或 ID 和令牌。点连接，确认数量和时间。此接口只读取频道历史，未单独抓取每个讨论串。

5. MemoraX Work · 如果提示限频，稍后再同步并适当延长间隔。缺少 scope 时重新安装应用并更换令牌。

## 同步与隐私

默认每 20 分钟在 MemoraX Work 运行时更新。开启「用于 MemoraX Work」后，相关记录可用于检索、整理和复盘，可能发送给所选模型。可在详情页暂停或断开。
