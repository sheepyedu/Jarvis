# Highlight.js 11.13.0

The bundled browser script combines the 36 common grammars and PowerShell from the
[official CDN package](https://www.npmjs.com/package/@highlightjs/cdn-assets/v/11.13.0).
See [LICENSE](LICENSE) for the BSD 3-Clause terms. The reader supplies its own colors.

## Rebuild

Use an empty temporary directory. Verify the npm archive before extracting it.

```sh
set -eu
version=11.13.0
expected='sha512-MLjGCvvXhQmBPuCFA0UWl7FGwL8mAsHASG6XJ2PdEq2ZGy/bVwEZRejnUIWzvfbtxUFR0ULNYU0jaw6pHjYJPg=='
curl -fsSL "https://registry.npmjs.org/@highlightjs/cdn-assets/-/cdn-assets-$version.tgz" -o assets.tgz
test "sha512-$(openssl dgst -sha512 -binary assets.tgz | openssl base64 -A)" = "$expected"
tar -xzf assets.tgz package/highlight.min.js package/languages/powershell.min.js package/LICENSE
{
    cat package/highlight.min.js
    printf '\n'
    cat package/languages/powershell.min.js
    printf '\n'
} > highlight.min.js
cp package/LICENSE LICENSE
shasum -a 256 highlight.min.js LICENSE
```

```text
54b01ac1ea8cfc6b5e76e78f4cd6722a639e408bd30fa59e0a8f28a6cd1e664d  highlight.min.js
6c081431591d9df696c82dc598fe1423765b8a299b200ed00b281afd0f64c490  LICENSE
```

For updates, review the [release notes](https://github.com/highlightjs/highlight.js/releases)
and retrieve the chosen version's integrity value with
`npm view @highlightjs/cdn-assets@<version> dist.integrity`. Update the version, hashes,
script and license together. Check `hljs.listLanguages()` for changes to the common
build, then run `Tools/check-chat-stream.sh` from the macOS project.
