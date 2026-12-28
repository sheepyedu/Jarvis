# Windows 首次 Dreaming 复核

对照 macOS/Jarvis 下的 FirstDreamReviewPlan.swift、DreamReview.swift、TaskSync.swift、DreamHarness.swift 和 MemoryConsolidation.swift。以下规则只适用于首次整理的候选与裁决。日常增量 Dreaming 和普通对话沿用各自工具权限。

## 候选从哪里来

新写入的卡片和未发布的创建草稿与同分类、同工作或个人领域、同私密状态的卡片比较。冻结卡排除。任一条件成立就展示线索，是否合并仍需模型明确投票。

- 标题及至多七个曾用名按兼容规范化、大小写、字母数字紧凑串、非 ASCII 字母二元组与英文词计算相似性。门槛为 75 分。两侧数字标记都存在而无交集时，不以相近措辞匹配。
- 正文头 512 个字符经规范化至少有 20 个字符，并且完整正文一致。仅前缀相同不算。
- 至少有两项不同的共同证据。比对全部引用，预览优先展示共同引用，单侧最多十项。Windows 另保留一种变更提醒。用户修改过的本轮已发布卡片与同轮另一张卡片只有一条共同来源时，可显示受保护提醒，禁止合并。

候选索引按标题、词、二元组、正文摘要与证据倒排。每次查询根据最低交集要求跳过最繁忙的一到两个词项，不再截断同名组。分页缓存只在 SQLite 本连接写入计数和外部数据版本不变时复用。投票本身不会改变已索引的卡片。大量完全相同的卡片仍可能产生平方级真实候选。

## 裁决、回滚和兼容

首次整理隐藏直接 memory_merge，dream_batch 和旧回执也不能绕过复核。memory_decide 支持候选 key，或通过 memory_lookup 实际读到的 left 和 right。短卡在候选页即可完成阅读。正文显示 clipped 时可用 memory_text 按 next 顺序补读，审计期间也支持 draft: 开头的草稿 ID。对长文只读取末段不能通过合并校验。

多项决策返回逐项 staged 或 fix 及累计 decided。单项无效仍沿用 Windows 错误码。重复裁决按同一对卡片覆盖。暂存不改原卡，提交时再次校验版本、草稿内容、私密状态、保护标记、右侧提醒和任务关联。同一保留卡可接收多项投票，合并正文必须一致且不超过 15000 个 Unicode 标量。拒绝交叉归并、与 uncertain 或 separate 冲突的归并，以及开闭状态相悖、截止时间冲突或关联不同项目的任务。

仅吸收本轮未改动的新卡或草稿。已发布人物保持独立。既有 Windows 测试要求允许两张尚未发布的人物草稿经明确投票合并，此处保留兼容。入库卡片沿用 db.merge 和原事务，合并引用、字段、链接、曾用名和重要性，保留唯一截止时间。常规卡片后续编辑如何保存曾用名由 life-store.cjs 决定。

Windows 保留原有分页字段与工具调用约定。完整阅读校验针对待归并的双方，不要求未参与投票的所有卡片重新逐张阅读。字符扫描使用 JavaScript Unicode 码点，罕见组合字形与 Swift 的 Character 分段可能不同。

## 本地复现

在 windows 目录使用项目要求的 Node 版本运行下列命令。各测试使用独立临时 SQLite 库和合成材料，无需模型、手机或网络。

```sh
node --test tests/dream-review-parity.test.cjs
node --test tests/dream-review-parity.test.cjs tests/dream-continuity.test.cjs tests/life.test.cjs tests/life-stale.test.cjs
```

压力用例创建 10088 张卡片，含 10000 张共享一条引用的旧卡与 87 张同名卡。七页必须完整返回 88 个不同候选，首次只扫描一遍旧库，新增卡片后重新扫描。耗时由测试输出，不设置依赖特定机器的固定毫秒门槛。测试在本机 Node 上执行，未覆盖真实账户或 Windows 实机。
