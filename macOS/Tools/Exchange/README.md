# Connector directory · 连接器目录

This is the catalog service and its static web UI. It is separate from the macOS build. It ships without hosted packages, deployment configuration, user submissions or signing credentials.

The public submission handler accepts a template name, a scope description and setup instructions. Submissions await review. The deployed catalog can also list separately maintained definitions. A community template uses the local file reader and cannot register an executable adapter.

这是独立的目录服务与网页前端。构建 macOS 客户端无需启动该服务。此目录不含线上托管包、部署配置、用户投稿与签名凭据。

社区投稿包含模板名称、读取范围说明和接入指南。审核后的社区模板使用本地文件读取器，不能注册可执行的适配器。目录也可列出单独维护的服务定义。

[Client · 客户端](../../Jarvis/ConnectorExchange.swift) · [Snapshot format · 快照格式](../../Jarvis/LocalConnector.swift) · [Setup guides · 接入指南](../../../connectors/CONNECTORS.md)
