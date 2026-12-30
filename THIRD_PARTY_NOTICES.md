# Third-party notices · 第三方声明

The [MIT license](LICENSE) covers the original Jarvis code. Third-party components keep their own terms and attribution. Application and service names belong to their respective owners.

Jarvis 自有代码采用 [MIT 许可证](LICENSE)。第三方组件保留各自的许可条款与作者署名。应用名称与服务名称归各自权利人所有。

| Component · 组件 | Use · 用途 | License · 许可 |
| :--- | :--- | :--- |
| Orca | Adapted agent and chat interactions · 智能体与对话交互 | [MIT, Lovecast Inc.](macOS/Resources/Orca-LICENSE.txt) |
| KaTeX | Offline math rendering · 离线公式渲染 | [MIT](macOS/Resources/Math/KaTeX-LICENSE.txt) |
| Pele | Diagram rendering · 流程图渲染 | [MIT and bundled notices](macOS/Resources/Math/Pele-LICENSE.txt) |
| DOMPurify | Diagram sanitization · 图表内容净化 | [Apache 2.0](macOS/Resources/Math/DOMPurify-LICENSE.txt) |
| Zstandard | Linked compression library · 压缩库 | [BSD, Meta Platforms, Inc. and affiliates](macOS/Resources/Zstandard-License.txt) |
| xterm.js | Terminal rendering · 终端渲染 | [MIT, xterm.js](macOS/Resources/Terminal/xterm-LICENSE.txt) |
| xterm.js add-ons | Terminal extensions · 终端扩展 | [Fit](macOS/Resources/Terminal/fit-LICENSE.txt) · [Search](macOS/Resources/Terminal/search-LICENSE.txt) · [Unicode 11](macOS/Resources/Terminal/unicode11-LICENSE.txt) · [Web links](macOS/Resources/Terminal/web-links-LICENSE.txt) |
| [WeCom CLI 1.3.6](https://www.npmjs.com/package/@wecom/cli-darwin-arm64/v/1.3.6) | Official macOS arm64 helper for authorized WeCom reads · 企业微信授权读取工具 | [MIT, © 2026 WeCom](connectors/jarvis_connectors/wecom/vendor/LICENSE) |
| Python 3.12 | Embedded interpreter · 内嵌解释器 | See `Contents/Resources/Connector/python/lib/python3.12/LICENSE.txt` in Jarvis.app |
| NumPy | DreamLite text statistics · 原文分块统计 | BSD-3-Clause and bundled component licenses in `numpy-*.dist-info/licenses/` |
| Beautiful Soup 4 / Soup Sieve | HTML and email extraction · 网页和邮件提取 | MIT · See the respective `.dist-info/licenses/` directories |
| HTTPX | Direct Ark requests · 方舟直连 | BSD-3-Clause · See `httpx-*.dist-info/licenses/` |
| Python distributions | Runtime adapters · 连接器运行依赖 | [Dependency lock](connectors/uv.lock) · [Runtime selection](connectors/jarvis_connectors/jarvis/pack.py) |

To inspect the bundled Python distributions, open the application bundle and look in `Contents/Resources/Connector/dependencies`. The distribution metadata and license files are kept alongside the packages. The lock file also includes development dependencies.

如需查看随应用分发的 Python 依赖，在「访达」中右键点按 Jarvis.app，选择「显示包内容」，进入 `Contents/Resources/Connector/dependencies`。依赖锁文件还包含开发和测试工具。


The WeCom helper and its license are bundled under `Contents/Resources/Connector/wecom/`. The [build script](connectors/jarvis_connectors/jarvis/pack.py) checks the pinned archive, executable digest, license and code signature.

企业微信官方工具与许可证随应用存放在 `Contents/Resources/Connector/wecom/`。构建时会核对固定版本的归档、可执行文件摘要、许可文本与代码签名。
