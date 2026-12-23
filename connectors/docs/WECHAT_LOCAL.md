# 微信 · 本地导入

本仓库包含[数据模板](../packages/wechat/README.md)和可读取用户所选文件的适配器。独立第三方程序单独分发。请仅选择有权处理的文件，并在开启 AI 整理之前核对同步范围。

运行 `cd connectors && .venv/bin/python tools/package_wechat.py` 可在本地生成数据模板 ZIP。修改模板后，需同步检查对应的 Swift 索引。

[使用说明](../packages/wechat/zh-Hans-human.md) · [English guide](../packages/wechat/en-human.md)
