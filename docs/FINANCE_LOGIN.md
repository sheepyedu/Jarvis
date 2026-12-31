# MemoraX Work 桌面登录

在 Mac 欢迎页选择「以游客身份使用」即可进入工作台，无需 MemoraX 登录。游客模式仅在本次运行期间有效，可在「设置 → 通用」退出游客模式或登录 MemoraX。退出游客模式会保留本机数据。

选择「在浏览器中登录」时，MemoraX Work 用系统浏览器打开 Finance 官网，收到本机回调后换证，再在线核对账号。设置 → 通用 → MemoraX 可查看当前邮箱、退出或换号。登录模块只访问换证、核对身份和退出三个接口。Codex CLI、各连接器和设备配对继续使用原来的授权。

**同一个 macOS 用户下的游客和不同账号共用本机工作区。** 退出会收起工作台和文件预览，保留聊天、记忆、待办、设置及已配对设备。Mac 应用仍在运行时，手机和手表按原设置继续工作。需要隔离工作区时，请使用不同的 macOS 用户。

## 本地 Debug 联调版

按 README 准备 Python 和 zstd 依赖，在仓库根目录运行以下命令。若静态库不在 Homebrew 的默认目录，可设置 `ZSTD_LIBRARY` 为本机 `libzstd.a` 的绝对路径。

```sh
bash macOS/build.sh
open "macOS/.build/Derived/Build/Products/Debug/MemoraX Work.app"
```

脚本默认构建 Debug 包。在 Xcode 中直接运行 Debug 也会使用同一组默认值，`JARVIS_FINANCE_CLIENT_ID` 为 `memorax-work-macos`，`JARVIS_FINANCE_CALLBACK_PATH` 为 `/work/callback`。联调客户端仅限本机临时签名的 Debug 包。需要测试仅游客模式时，用 `JARVIS_FINANCE_WORK_TEST=0 bash macOS/build.sh` 构建。

官网授权对象显示为 Work，回调地址为 `http://127.0.0.1:<随机端口>/work/callback`。MemoraX Work 每次发起登录时创建独立的 Secure Enclave 密钥，不读取 Work 的密钥、凭证或用户目录。会话仅保存在本次进程中。关窗后可重开，退出应用后需要重新登录。结束联调时建议先在设置中退出账号，单纯退出应用不会向服务端发送撤销请求。

## MemoraX Work 签名包

Release 构建默认仅支持游客模式。要启用正式登录，需准备与 Finance 官网和 Account 同时登记的 MemoraX Work 专属客户端、回调路径及 `account.me.read` 权限。当前授权入口固定为 `https://finance.memorax.net/work/authorize`。签名团队的描述文件须覆盖 `local.jarvis.desktop` 和该应用专属的钥匙串访问组。将下列构建设置写入仓库外的私有 xcconfig。

```xcconfig
DEVELOPMENT_TEAM = <team>
CODE_SIGN_IDENTITY = <identity>
PROVISIONING_PROFILE_SPECIFIER = <profile>
JARVIS_FINANCE_CLIENT_ID = <registered-client>
JARVIS_FINANCE_CALLBACK_PATH = /<registered-path>
```

```sh
JARVIS_SIGNING_XCCONFIG=/absolute/path/to/private.xcconfig CONFIGURATION=Release bash macOS/build.sh
```

签名版只把刷新凭证存入本机钥匙串，设备私钥由 Secure Enclave 保管。访问令牌仅在身份核对期间使用。重启后先轮换，再核对身份。应用不轮询业务接口，网页撤销在下次在线核对或轮换时生效。会话截止以首次登录的服务端期限为上限，最长 30 天。不能确认第二轮刷新结果时必须重新授权。若无法确认本地退出，窗口会保持锁定并提供重试。

## 验证

```sh
bash macOS/Tools/check-finance-login.sh
bash macOS/Tools/check-finance-window.sh
bash macOS/Tools/check-mobile-gateway.sh
bash watchOS/Tools/check-watch.sh
```

前两项分别加入 `./check swift` 和 `./check gui`。使用合成数据和本机回环，不需要真人账号。可设置 `FINANCE_DPOP_SAMPLES` 为交接包中样例 JSON 的绝对路径，额外校验全部原始样例。

发布前另用专属标识和真实签名包核对以下行为。记录测试环境、构建版本、状态码和核对结果，勿记录授权地址参数、邮箱、令牌、证明或设备密钥。

- [ ] 游客无需浏览器授权即可使用本机资料与待办。退出游客模式或切换为已登录账号后仍能读取同一份本机数据。
- [ ] 网页已登录和未登录都能完成授权、回跳和在线身份核对。拒绝或取消后仍停留在登录页。
- [ ] 重启后刷新值已轮换，账号、会话和绝对截止不变。锁住钥匙串、断网再重试，不丢失仍可安全恢复的会话。
- [ ] 本机退出后立即重启不会恢复旧账号。换号能看到之前创建的测试待办。官网撤销后再次启动进入登录页。
- [ ] 同一条手机连接在登录前后和退出后均可改待办。验证真机推送和手表双向同步。
- [ ] 验证旧版升级的数据保留、签名连续性和更新包白名单。若产生 embedded.provisionprofile，核对签名与文件清单后再发布。
