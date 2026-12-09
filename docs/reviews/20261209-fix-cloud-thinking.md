# 修复：学习计划「云端返回了空内容」（v2.9.2）

日期：2026-12-09　｜　类型：fix　｜　影响版本：2.9.0 / 2.9.1　｜　修复版本：2.9.2+24

## 1. 现象

助手左栏 → `/计划 C:\Users\Administrator\Desktop\论文`，卡片连续两次 `error`：

```
学习计划   C:\Users\Administrator\Desktop\论文   error
云端返回了空内容
```

`db/agent/session-*.jsonl` 记录两次失败（16:46:59、16:47:42，第二次只用了 1.2 秒）。
`error.log` 里查不到任何记录——这条路径当时是静默失败的。

## 2. 根因（实测，不是猜）

当前 `models.json` 里 `plan` 角色指向云端 `hy4-flash`
（`https://tokenhub.tencentmaas.com/v1`）。用真实 prompt 直连该接口：

```
prompt_chars  274802        prompt_tokens 88036
completion_tokens 1500      reasoning_tokens 1500   （正文 0 字）
finish_reason length        HTTP 200
```

三个问题叠在一起：

1. **思维链把输出预算吃光**。混元 `hy4-flash` 是思考型模型：先写
   `message.reasoning_content`，再写 `message.content`。请求没带
   `thinking: disabled`，1500 tokens 全花在思考上，`content` 是空串、
   `finish_reason=length`。代码把它当「云端返回了空内容」直接抛。
   对照实验：带 `thinking:{type:disabled}` → `reasoning_tokens=0`、正文 45 字、2 秒返回。
2. **预算本身也偏小**。`CloudCompleter` 默认 `max_tokens=1500`，
   7 天计划正文约 3500 字（≈2400 tokens），不关思考时永远不够。
3. **材料上限是假的**。`readMaterials` 只判断「当前还没满就整份追加」，一个 10 万字的
   PDF 直接把 20 万字预算顶到 27.4 万字（≈8.8 万 tokens）。

## 3. 改动

- `lib/rag/cloud_client.dart`
  - 新增 `_postChat`：非流式与流式请求**默认带 `thinking:{type:"disabled"}`**；
    服务端返回 400（严格 OpenAI 兼容不认这个字段）时读掉错误体、退回不带参数的请求，
    并按 baseUrl 记住「不支持」，后续不再多打一次；
  - 新增 `CloudMessage` / `_parseMessage`：统一解析 `content` / `reasoning_content` /
    `finish_reason`，`error` 字段直接转成可读错误；
  - `CloudCompleter`：默认 `max_tokens` 1500 → **4096**；正文为空且
    `finish_reason=length` 时按 ×3 自动重发（4096 → 12288）最多两次；
    仍为空则抛能照做的错误（「模型把 N tokens 全用在思考上…换非思考模型或减少材料」）；
  - `CloudAnswerer.complete`：160 → 400（追问改词同样可能被思考吃光）；
  - 流式：只收到 `reasoning_content`、没有正文时不再静默返回空回答，改为报错。
- `lib/rag/material_reader.dart`
  - `maxChars` 变**硬上限**（按剩余额度截断并写「后面不再发送」）；
  - 新增 `maxCharsPerFile`（默认 0 = 不限制，保持分词导入原行为）。
- `lib/rag/study_planner.dart`：学习计划默认 8 万字总预算、单文件 2.5 万字；
  截断提示写进 prompt，让模型知道材料是节选。
- `lib/state/rag_controller.dart`：`planStudy` 成功/失败都写 `db/agent/runs.jsonl`。
- `lib/features/assistant/assistant_cards.dart`：`error` 状态加「重试」按钮
  （不必重新选文件夹）；`preview` 显示材料截断等提示。
- 版本 2.9.1+23 → 2.9.2+24（pubspec / 状态栏 / 关于页 / README / 使用说明）。

## 4. 验证

- `flutter analyze`：No issues found（41.9s）。
- `flutter test`：**381 passed + 2 skipped**（v2.9.1 为 376 + 2，新增 5 条：
  关思考参数、预算溢出重发、400 退回、空正文报因、`maxChars` 硬上限）。
- 真实调用（同一份 `论文` 文件夹、同一个 `hy4-flash`）：
  `prompt 81,663 字 → 7 天计划，16 秒，附件引用 15 处`，标题如
  「D1 · 建立大模型学习全景地图」「D4 · DeepSeek 后训练、GRPO 与工具调用中的思考」。
- 修复前同目录：88,036 prompt tokens → 0 字正文；修复后：约 26k tokens → 正常 JSON。

## 5. 风险与遗留

- 关思考会牺牲一点推理深度：结构化输出（计划/切分/蒸馏）用不上长思维链，可接受；
- 少数服务端把未知字段当 400：已自动退回，代价是一次多余请求（每地址只发生一次）；
- 材料超 8 万字会被截断，靠后的章节不参与排期，卡片上会提示；
- 未改 schema、未改数据目录，无迁移。

## 6. 回滚

`git revert <本提交 sha>`；安装回滚用 2.9.1 包覆盖。零数据风险。
