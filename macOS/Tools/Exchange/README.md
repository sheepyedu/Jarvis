# Connector directory · 连接器目录

This optional service and its web UI are separate from the macOS build. Stage the five public JSON definitions from the reviewed bilingual guides. Supply hosted ZIPs, deployment configuration and signing credentials separately. Keep all private keys outside the service directory.

The public submission handler accepts a template name, a scope description and setup instructions. Submissions await review. The deployed catalog can also list separately maintained definitions. A community template uses the local file reader and cannot register an executable adapter.

## 部署奇异点连接器目录

在仓库根目录执行以下命令。目标目录须尚不存在。脚本从双语指南生成五份公开定义，核对客户端内置摘要，仅复制网页和服务端程序。

```sh
python3 -B macOS/Tools/Exchange/build.py --stage .build/oddot-catalog
```

1. 将生成的目录部署到服务器。在服务账户下设置可写的独立 `STATE_DIRECTORY`，默认值为 `/var/lib/oddot-connectors`。运行 `python3 server.py`。它监听 `127.0.0.1:18764`，切换前先确认端口未被旧服务占用。
2. 在 `https://syhy.work/oddot-connectors/` 反向代理到该服务，去掉路径前缀。核对 `index.json` 返回五项，逐一检查 `packages/<id>.json` 的格式为 `oddot.connector.v1`，并在客户端验证下载与导入。网站和目录列表只列出服务器上实际存在的完整 ZIP 包。
3. 完整工具包由发布者另行审核，放在 `server.py` 同级并命名为 `<id>.zip`。其中的 `connector.json` 须与线上定义字节一致。单独发布修订时，使用与 `SourceDigests.swift` 公钥匹配的 Ed25519 私钥对原始 JSON 字节签名，将 Base64 签名保存为 `<id>.sig`，完整包内附 `connector.sig`。私钥留在离线发布机。
4. 修改指南时，审阅改动后运行 `python3 -B macOS/Tools/Exchange/build.py --update-pins`，重新生成服务目录并重新构建客户端。旧版投稿及部署凭据不在源码中，迁移前单独备份，按新版格式重新审核。

社区投稿包含模板名称、读取范围说明和接入指南。审核后的社区模板使用本地文件读取器，不能注册可执行的适配器。目录也可列出单独维护的服务定义。

[Client · 客户端](../../Oddot/ConnectorExchange.swift) · [Snapshot format · 快照格式](../../Oddot/LocalConnector.swift) · [Setup guides · 接入指南](../../../connectors/CONNECTORS.md)
