# MemoraX Work Relay

个人自托管的加密中继，支持 Node.js、Docker 和 Cloudflare Workers。没有 Apple 推送密钥也可以开始配对。
A self-hosted relay for your Mac and paired devices. Pairing works before you have an Apple push key.

[中文部署](#中文部署) · [English setup](#english-setup) · [Wire details](#wire-details) · [Checks](#checks)

## 中文部署

中继只转发握手信封和端到端加密的数据，不持有配对码、会话密钥或设备私钥。网络服务商仍能看到连接时间、IP、流量等元数据。中继处理路由 ID、设备 UUID、登录凭据及 APNs 令牌。公网部署推荐在所有客户端和中继端配置同一个随机 `RELAY_ACCESS_TOKEN`，可用 `openssl rand -hex 32` 生成。令牌只通过 HTTPS/WSS 的 Bearer 头发送，请勿附在 URL 中。

**已有 Node.js 20+ 时可直接试用。** 从项目根目录运行以下命令，无需安装 npm 包。默认模式为 `queue`。裸服务默认监听 `0.0.0.0:8787`，本机测试建议限制到回环地址。公网请用下面的 HTTPS 方案。

```sh
cd relay/server
RELAY_HOST=127.0.0.1 node server.mjs
# In a second terminal
curl -fsS http://127.0.0.1:8787/health
```

### A · Cloudflare Workers 免费套餐，约 3 分钟

1. 安装 Node.js 和 npm，准备好 Cloudflare 账号。请保留整个 `relay/` 目录，两种部署共用 `server/` 中的协议模块。
2. 进入 `relay/cloudflare`。已有登录时，一条 `npx wrangler deploy` 即可部署。首次使用按下面的命令登录。浏览器中确认自己的账号。免费套餐使用 SQLite Durable Objects，受[账户配额](https://developers.cloudflare.com/durable-objects/platform/pricing/)限制。
3. 复制命令返回的 `https://…workers.dev` 地址。访问 `/health`，确认 `ok` 为 `true`。将这个 HTTPS 根地址填到 Mac 设置中，按同一令牌配置手机，然后扫描配对码。

```sh
cd relay/cloudflare
npx wrangler login
npx wrangler deploy
npx wrangler secret put RELAY_ACCESS_TOKEN
```

最后一条命令会交互式读取令牌。如需首次发布即启用认证，可先在 Cloudflare 中为该 Worker 创建此密钥或用 Wrangler 的 [secrets 文件部署](https://developers.cloudflare.com/workers/configuration/secrets/)。生产配置已关闭 Workers Observability。不要开启包含完整请求 URL、头部或正文的日志。Wrangler 本地调试可能独立保存请求 URL，请仅使用模拟数据。

### B · Docker + Caddy，约 2 分钟

1. 将域名的 A 记录以及适用的 AAAA 记录指向 VPS，放行 TCP 80 和 443，确保端口未被占用。VPS 需有 Docker 和 Compose。
2. 在 VPS 的 `relay/server` 复制示例配置，填写 `RELAY_DOMAIN`，只写域名。将生成的随机令牌填入 `RELAY_ACCESS_TOKEN`。保存后设置 `chmod 600 .env`。
3. 运行 Compose。Caddy 自动向 Let's Encrypt 申请 HTTPS 证书。外部连接走 443，Node 端口不对公网发布。首次签发可能需要等待 DNS 生效。

```sh
cd relay/server
cp .env.example .env
# Edit .env and replace relay.example.com
chmod 600 .env
docker compose up -d
docker compose ps
curl -fsS https://relay.example.com/health
```

更新服务用 `docker compose up -d --build`。停止用 `docker compose down`，保留证书卷。只对中继启用经过字段筛选的应用日志，Caddy 关闭请求日志和容器日志。

### C · SSH 一键部署

在 Mac 的 `relay/server` 中运行 `./deploy-ssh.sh user@host`。可使用同目录 `.env`，也可按下面的方式直接指定域名。Mac 设置的部署按钮调用同一个脚本。优先使用已有的 SSH 密钥和已核实的主机指纹。非 root 用户需要免交互 sudo。可用 `SSH_PORT=2222` 指定端口。

```sh
cd relay/server
./deploy-ssh.sh user@host relay.example.com
```

- 有域名并可用 Docker Compose 时采用 Compose。否则使用 systemd，复用 Node 20+ 和 Caddy 2，缺少时为 x86_64 或 arm64 的 glibc Linux 下载并校验固定版本，安装在 `/opt/jarvis-relay`。需要 bash、curl、tar、xz、sha256sum。脚本安装独立服务，未修改现有反向代理。请先腾出 80 和 443。
- 无域名时仅在 VPS 上提供 `http://127.0.0.1:8787`，没有 systemd 时可回退到 Docker。可用 `ssh -N -L 8787:127.0.0.1:8787 user@host` 后本机检查。手机远程访问需要 HTTPS 域名或已有的安全反向代理。
- 脚本会传输白名单内的中继配置，命令行中不传令牌。仅在指定 `--with-key` 时上传 `secrets/AuthKey.p8`。`APNS_KEY_PEM` 本身就是私钥，写入 `.env` 也会随配置上传。不要把任何密钥放入代码库。服务重启后 Node 的内存队列、令牌注册和首次绑定记录都会清空。
- 验收应看到 `MemoraX Work Relay ready (…) https://你的域名`。如果失败，请检查公网 DNS、HTTPS 端口和 `systemctl status jarvis-relay` 或 `docker compose ps`。请勿上传含敏感参数的诊断日志。

### 稍后启用 Apple 推送

1. 在 [Apple Developer](https://developer.apple.com/account/resources/authkeys/list) 的 Keys 新建密钥，勾选 Apple Push Notifications service，选择符合当前 App 和环境的权限。下载一次性提供的 `.p8` 私钥，妥善备份并记下 Key ID。在 Membership 查看 Team ID。Bundle ID 必须是安装在手机上的主 App 的 ID。为 App ID 和签名配置启用 Push Notifications。
2. 先保留 `APNS_MODE=queue` 或 `mock` 测试推送。两者都只缓存密文，每设备最多 100 条，24 小时过期，取件即移除。Node 存内存，Worker 存 Durable Object。切换到 APNs 不会自动补发队列里的消息。
3. 配置如下四项，再切换到 `apns`。裸 Node 使用实际绝对路径，通过进程环境或 Node 20.6+ 的 `node --env-file=.env server.mjs` 加载。Docker 和 SSH 请按下方方式放置密钥，保留默认路径，勿填写 Mac 上的本地路径。

```dotenv
APNS_MODE=apns
APNS_KEY_ID=YOUR_KEY_ID
APNS_TEAM_ID=YOUR_TEAM_ID
APNS_BUNDLE_ID=your.app.bundle.id
APNS_KEY_PATH=/absolute/path/to/AuthKey.p8
```

4. Docker 在 VPS 上把密钥放到 `relay/server/secrets/AuthKey.p8`，确保容器内的非 root 用户 UID 1000 只读可访问。`.env` 中省略 `APNS_KEY_PATH` 和 `APNS_KEY_PEM` 后重建。SSH 部署则在 Mac 的相同位置放密钥，使用 `./deploy-ssh.sh user@host relay.example.com --with-key`。systemd 密钥文件模式需要支持 `LoadCredential` 的版本。也可以在安全环境变量 `APNS_KEY_PEM` 中提供 PEM 字符串，支持用字面量 `\n` 表示换行。
5. Worker 使用下面的 secret 命令，文件内容从标准输入读取。将 `wrangler.toml` 的 `APNS_MODE` 改为 `"apns"` 后重新部署。不要把 PEM 放在 `[vars]`。
6. 在 `/health` 核对 `apnsMode`，用已注册推送令牌的真机测试。开发签名使用 `sandbox: true`，TestFlight 和生产签名使用 `false`。`delivered: "apns"` 表示 Apple 接受请求。锁屏具体内容由手机本地解密后显示，解密失败时只有通用提示。缺少密钥或配置错误时，显式 `apns` 模式会报错，请调回 `queue` 排查。

```sh
# Docker, from relay/server on the VPS
sudo install -d -m 0700 -o 1000 secrets
sudo install -m 0400 -o 1000 /secure/path/AuthKey.p8 secrets/AuthKey.p8
docker compose up -d --build --force-recreate

# Workers, from relay/cloudflare
npx wrangler secret put APNS_KEY_PEM < /secure/path/AuthKey.p8
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_TEAM_ID
npx wrangler secret put APNS_BUNDLE_ID
# Set APNS_MODE = "apns" in wrangler.toml
npx wrangler deploy
```

## English setup

The Mac and paired devices keep their pairing codes, private keys, session keys and push decryption keys. The relay processes public handshake envelopes, routing metadata, APNs tokens and opaque ciphertext. Operators and network providers can still observe timing, IP addresses and traffic volume. Use a random `RELAY_ACCESS_TOKEN` on public deployments. Generate one with `openssl rand -hex 32` and configure the same value on the Mac and phone. Send it only in the Bearer header over HTTPS/WSS.

For a local smoke test, run `cd relay/server` and `RELAY_HOST=127.0.0.1 node server.mjs` with Node 20 or newer. No npm install is required. Open `http://127.0.0.1:8787/` and check `/health`. Without a bind override the bare server listens on `0.0.0.0:8787`. Use TLS for public access.

### A · Cloudflare Workers Free, about 3 minutes

1. Install Node and npm, sign in to Cloudflare and keep the entire `relay/` directory together. The Worker imports shared wire modules from `server/`. Its SQLite-backed Durable Objects are [available on Workers Free](https://developers.cloudflare.com/durable-objects/platform/pricing/) within account quotas.
2. Run `cd relay/cloudflare`, then `npx wrangler login` if needed. Deploy with `npx wrangler deploy`. Set the optional token with `npx wrangler secret put RELAY_ACCESS_TOKEN`. For protection from the very first deployment, use a preconfigured secret or a [Wrangler secrets file](https://developers.cloudflare.com/workers/configuration/secrets/).
3. Open the returned `https://…workers.dev/health` URL and check `ok`. Enter the root HTTPS URL in Mac Settings and scan its pairing QR on the phone. Leave invocation tracing and request logging off. Wrangler development tools may separately persist request URLs, so test with synthetic data only.

### B · Docker and Caddy on a VPS, about 2 minutes

Point your DNS A and any AAAA records at the VPS. Allow inbound TCP 80 and 443 and ensure nothing else occupies those ports. Install Docker Engine with Compose. From `relay/server` run `cp .env.example .env`, set `RELAY_DOMAIN` to the bare DNS name, set the token and run `chmod 600 .env`. Start with `docker compose up -d`. Caddy obtains a Let's Encrypt certificate and proxies the WebSocket and HTTP routes. Only the proxy is published. Check `docker compose ps` and `https://your-domain/health` after DNS and TLS converge. Upgrade with `docker compose up -d --build`. Use `docker compose down` to stop without deleting certificate volumes.

### C · One-command SSH deploy from your Mac

From `relay/server` run `./deploy-ssh.sh user@host` using your local `.env`, or pass a domain as `./deploy-ssh.sh user@host relay.example.com`. Set `SSH_PORT` for a non-default port. The Mac Settings button can invoke the same script. Use a trusted SSH host with verified host keys and root or passwordless sudo. Host credentials stay in SSH. The installer transports only allowlisted settings and server files. It sends `secrets/AuthKey.p8` only with `--with-key`. A PEM value in `.env` travels with the settings.

With a domain and Docker Compose available, the script starts the Compose stack. Otherwise it uses systemd and installs dedicated units under `/etc/systemd/system`. It uses existing Node 20+ and Caddy 2 or downloads checksum-pinned official binaries into `/opt/jarvis-relay` on glibc Linux x86_64/arm64. Have bash, curl, tar, xz and sha256sum available. Existing reverse proxy configurations are left intact. With no domain, the service binds only to VPS loopback, with Docker as a fallback on hosts without systemd. Check locally via `ssh -N -L 8787:127.0.0.1:8787 user@host`. Remote phone use needs a TLS endpoint. Look for the final `MemoraX Work Relay ready (…)` line. Check DNS, occupied ports, service status and TLS if the readiness check fails.

### Adding Apple push notifications later

1. In [Apple Developer Keys](https://developer.apple.com/account/resources/authkeys/list), create a key with the Apple Push Notifications service enabled for the intended topic and environment. Download and back up the one-time `.p8` key. Record its Key ID, your Membership Team ID and the main iOS app's bundle ID. Enable push for that app identifier and signing profile.
2. Until then, use `APNS_MODE=queue` or `mock`. Both keep at most 100 encrypted items per device for 24 hours. Pending reads drain them once. Node stores them in memory, so restart clears queues, registration and owner pins. The Worker persists them in Durable Objects. Changing modes does not resend old items automatically.
3. Set `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` and either `APNS_KEY_PATH` or `APNS_KEY_PEM`. Set `APNS_MODE=apns`. Bare Node accepts exported variables or `node --env-file=.env server.mjs` on Node 20.6+. A PEM can use literal `\n` separators. Keep all secrets out of source control.
4. For Docker, leave the path and PEM overrides unset. Run the Docker key-install commands above from `relay/server` so only container UID 1000 can read the mounted key. Recreate the containers. For SSH, put the key in `secrets/AuthKey.p8` locally and rerun `./deploy-ssh.sh user@host relay.example.com --with-key`. A file-based systemd key requires `LoadCredential` support.
5. For Workers, run the four `wrangler secret put` commands above from `relay/cloudflare`. Change `APNS_MODE` to `"apns"` in `wrangler.toml` and redeploy. Never put a PEM in `[vars]`.
6. Confirm `apnsMode` at `/health`, register a fresh device token and send a test from the Mac. Development builds use `sandbox: true` and TestFlight/App Store builds use `false`. An APNs success means Apple accepted the request. The extension on the phone decrypts the content locally. If decryption fails, only a generic message is shown. Invalid provider configuration fails closed in explicit APNs mode. Switch back to `queue` while fixing it.

## Wire details

The [mobile contract](../docs/MOBILE_CONTRACT.md) defines the protocol. Node and the Worker use the same routing, status, push validation, queue and APNs payload code.

- `GET /health` and `GET /` are public. The Worker reports the age of its current isolate since the first request. All `/v1/` endpoints require `Authorization: Bearer …` when configured.
- `GET /v1/ws?role=host|client&rid=<64 lowercase hex>&conn=<optional ID>` upgrades the connection. The room holds one host and up to eight clients. A new host replaces the old one. A client may request a unique `conn` of 1–128 ASCII letters, digits or `._~-`. Otherwise the relay assigns a UUID. A live collision returns 409. A ninth client gets 429.
- A client sends a raw JSON frame or `{"to":"host","client_id":"…","frame":{…}}`. The host receives `{"cid":"…","frame":{…}}` using the socket's assigned ID. A host sends `{"to":"<cid>","frame":{…}}` or targets `"*"` for all clients. Recipients get the inner frame. JSON can use text or binary transport. Membership changes emit `{"t":"relay_status","host_online":true,"clients":1}`.
- Inbound messages are limited to 512 KiB and 240 per rolling second. Node also validates each RFC 6455 fragment and limits stalled writes. Node initiates a Ping every 20 seconds. Both Mac and iOS send their own 20-second Pings. [Cloudflare answers protocol Pings while hibernating](https://developers.cloudflare.com/durable-objects/best-practices/websockets/#automatic-pingpong-handling). Its hibernation API exposes no server control-frame sender.
- `POST /v1/push/register` accepts `rid`, `device_id` (UUID), `device_token` and optional `sandbox`. Without an operator token, include a 64-character lowercase hex `host_secret_hash`. The first registration pins its verifier to the room and later changes require the same proof. Treat the hash as a credential. Provision the operator token to avoid a first-registration race on an untrusted network.
- `POST /v1/push/send` accepts `rid`, `device_id`, `enc` (up to 3,000 unpadded base64url characters) and optional `sandbox`. Queue/mock can receive a push before APNs registration. APNs needs a registered token. The relay ignores caller-supplied fallback text and sends the fixed generic alert, `mutable-content: 1`, `jarvis_v`, `device_id` and `enc`. It signs a new [ES256 provider token](https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns) after 50 minutes.
- `GET /v1/push/pending?rid=…&device_id=…` returns `{"ok":true,"items":[{"id":"…","device_id":"…","enc":"…"}]}` in FIFO order. Device UUID spelling must match registration and encryption. A routing capability and device ID allow a drain when Bearer auth is disabled. Keep them out of access logs. Use a fresh registration after restarting a Node deployment.
- The extra AES-GCM storage wrapping uses a routing-derived key. It shields stored tokens and opaque items from accidental dumps. The relay knows the routing capability and can unwrap this outer layer. The actual E2EE push key never reaches it. Application logs allow only timestamp, event, eight-character routing prefix, byte count and HTTP status. Disable independent tracing, HTTP access logs and verbose network debugging on your proxy and hosting platform.

## Checks

From the project root, `node --test relay/tests/*.test.mjs` exercises real TCP/WebSocket traffic, a loopback HTTP/2 provider, P-256 signatures, rate and size limits, reconnects, slow readers, raw storage and log canaries, SSH packaging, and the Worker with a hibernation/storage mock. No external npm packages are required. SSH packaging tests require the standard macOS/Linux shell and tar tools.

### Loopback interop and load

从 MemoraX Work 根目录顺序运行。场景脚本使用临时端口和合成数据，每个场景启动独立的 Node 中继。默认 20 秒心跳的两个漏答场景各需约 40 秒，并行执行。压力脚本另起子进程运行中继，一档最多同时占用 2,304 条 WebSocket 连接，建议每进程可用文件描述符至少 2,500 个。无需更改系统网络或部署外部服务。

Run the commands below from the MemoraX Work root. The matrix uses synthetic traffic and ephemeral loopback ports. Two real heartbeat timeouts run concurrently for about 40 seconds. The load driver launches a separate service process and holds up to 2,304 WebSockets at once. Allow roughly 2,500 file descriptors per process. Both scripts accept only local test parameters. Neither takes an external endpoint.

```sh
mkdir -p output/interop72/relay
node --test relay/tests/*.test.mjs > output/interop72/relay/tests.txt
node relay/tests/interop/matrix.mjs
node relay/tests/interop/load.mjs
node relay/tests/interop/report.mjs
```

The report (`output/interop72/relay/report.md`) checks the case ledger (`output/interop72/relay/cases.jsonl`), input digests and load measurements (`output/interop72/relay/load.jsonl`). `node relay/tests/interop/matrix.mjs retry R097 R286` writes separate retry files. The link proxy drops, delays, duplicates or reorders whole WebSocket messages. Only the queue clock is virtual. Reported latency includes local scheduling and the driver. This lab does not measure public-network capacity, physical devices or end-to-end decryption.

For optional type and bundle checks, run `cd relay/cloudflare && npm ci && npm run typecheck && npm run dry-run`. Run `npx wrangler dev --local` for a local workerd instance. Use only synthetic routing IDs and device tokens. Real APNs delivery requires an Apple key, a correctly signed app, a registered device and outbound Apple connectivity.
