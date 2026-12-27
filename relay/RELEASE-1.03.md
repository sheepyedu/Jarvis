# Jarvis Relay 1.03（72）

这是手机与 Mac 之间的传输服务。主机与手机分别建立出站连接，Mac 负责执行请求。手表的待办和录音使用独立的 iCloud 路径。

## 部署

1. 下载 Relay 包并解压。选择安装了 Docker Compose 的 Linux 服务器，准备独立的域名，DNS 指向该服务器。确认 80 和 443 没有被其他服务占用。若已有反向代理，请按 README 配置独立入口，保留原有站点。
2. 进入包含 docker-compose.yml 的 server 目录，运行下列前两行。编辑新建的 .env，设置 RELAY_DOMAIN 为自己的域名，使用本地生成的独立随机令牌作为 RELAY_ACCESS_TOKEN。不要上传 .env 或把令牌放入二维码。初次验证可先设置 APNS_MODE=queue。
3. 执行后两行启动服务并核对健康状态。将 relay.example.com 换成实际域名。

```sh
umask 077
cp -n .env.example .env
docker compose up -d --build
curl --fail https://relay.example.com/health
```

4. 在 Mac 的「设置 → 手机端」填入 HTTPS 地址和同一令牌。手机扫码配对，按提示单独输入令牌。确认显示远程中继。断开同一 Wi-Fi 后新增一条测试待办，核对两端都能看到。
5. queue 模式把加密通知暂存在内存，服务重启可能丢失未取回通知。需要锁屏通知时，请按 README 的 APNs 章节配置自己的密钥、团队与主应用标识，在已签名的实体手机上授权通知。密钥只保存在受控服务器。服务更新使用 docker compose up -d --build。

另有 Cloudflare Workers 或 SSH 部署选项，参见 relay/README.md。此包不附带公共账户、访问令牌、Apple 私钥或第三方服务器权限。

## English quick start

Use a dedicated DNS name and a Linux server with Docker Compose. In the server directory create .env from .env.example. Set RELAY_DOMAIN and a unique random RELAY_ACCESS_TOKEN, start Compose, and check /health over HTTPS. Configure this URL and token in Settings → Mobile on your Mac. Pair the iPhone and check a test task over a different network. Queue mode holds encrypted notifications in memory. For lock screen delivery configure APNs and a signed device using the included README. Watch data travels separately through iCloud.
