# 上架 App Store：合规、Onboarding 与内置模型

- 状态：进行中。代码侧 P0–P2 的主要项已合并（见“进度”）；剩下的需要维护者的账号和决定，
  清单在 `docs/app-store-submission.md`。
- 日期：2026-12-03
- 相关：`App/LedgerMobile/FEATURE_PARITY.md`、`App/LedgerMobile/Runtime/THIRD_PARTY.md`、
  `docs/plans/20261115-local-cloud-agent.md`、`.agents/skills/ios-release/SKILL.md`

## 目标

App 从“自己用 + SideStore 分发”转为在 App Store 对外发售。新用户不懂 Beancount、
没有 API Key，也要能在几分钟内开好账本并用上账本助手。

## 已定

1. **Beancount 保留。** 内嵌的 Beancount 3.2.3（GPL-2.0-only）继续用作校验器。仓库保持公开，
   `Runtime/THIRD_PARTY.md` 列出来源和许可证，App 内“关于 → 开源许可”给出源码地址。
2. **先上海外区。** 中国大陆区需要 App 备案和生成式 AI 备案，等内置模型的供应商定下来再评估。
   首发语言为英文和简体中文（英文翻译已基本完成）。
3. **订阅 + 额度。** 内置模型按订阅收费，订阅里含月度额度；免费档包含开账和少量额度。
   在 App 内卖 AI 额度必须走苹果内购（审核指南 3.1.1）。
4. **仓库继续公开。**
5. **内置 Linux 保留，改为按需下载。**（见 P0）

## 进度（2026-12-04）

| PR | 内容 |
| --- | --- |
| #800 | 中转服务 `ledger-ai-relay`（StoreKit 验签、令牌、额度、转发 DeepSeek）与内核 `builtin` provider |
| #801 | App 接入内置模型、StoreKit 2 订阅、额度与订阅页、额度用完的提示 |
| #802 | 发给 AI 前征得同意（5.1.2(i)）、三份 `PrivacyInfo.xcprivacy` |
| #803 | 内置 Linux 改为点了才下载（Alpine 官方镜像 + 钉住的 SHA-256） |
| #804 | 发版打包从仓库变量 `LEDGER_AI_RELAY_URL` 传入中转地址 |
| #805 | 中转额度可存 Postgres（多实例 / Cloud Run） |
| #806 | 免费会话按来源地址限流 |
| #807 | 欢迎页「先看看示例账本」 |
| #808 | App Store 提交清单、iOS 隐私政策 |
| #809 | 欢迎页简化为「从零新建 / 我已有账本 / 示例账本」 |
| #810 | 字符串目录与代码同步，补齐 913 条英文；`scripts/sync-ios-strings.sh` |
| #811 | 免费档用 App Attest 绑定真实设备（中转校验 + App 端证明，默认不强制） |
| #812 | AI 开账时额度用完给出订阅与表单向导 |
| #813 | 第一套 App Store 截图（中英，6.9 寸）与截图脚本 |
| #814 | 通知权限等回答跑满 8 秒才问 |
| #816 | 批量加标签的「应用」被键盘挡住、点成字母（二分到 #794 引入） |
| #817 | iPad 助手页消息被侧边栏盖住；13 寸 iPad 截图 |
| #818 | 示例账本按天挪到今天，不再有未来日期；iPad 欢迎页限宽 |
| #819 | 英文界面用英文示例账本（`examples/sample-ledger-en`） |
| 本 PR | 最终的中英 iPhone / iPad 商店截图 |

未做：改名（需要维护者选）、匿名漏斗统计、“高级”收纳（看过更多页，
暂不需要）、新手清单、Foundation Models 小任务；App Attest 需要真机确认后再开
`RELAY_ATTEST_REQUIRED`。

## 阶段

### P0 合规（上架前必须完成）

| 项 | 做法 |
| --- | --- |
| 内置 Linux | 保留（moshi、Root Shell、ServerBox 等都在 App Store 内置 shell），但改为**用户点进去后选择下载**：App 不再打包 Alpine 根文件系统，iSH 引擎照旧链接；在“助手设置 → 内置 Linux”或“更多 → 终端”里点“下载”后，从 Alpine 官方镜像取根文件系统，按 App 内写死的 SHA-256 校验后解包（#803，不需要我们发布文件）。下载之前，`bash` 工具、终端和 Linux 文件都不出现。审核说明里写清楚：这是用户态解释执行、只能看到对话草稿目录、默认不安装。许可证见下方“内置 Linux 的许可证” |
| 隐私清单 | 主 App、小组件、分享扩展各一份 `PrivacyInfo.xcprivacy`，声明 UserDefaults、文件时间戳、可用空间等 required-reason API |
| 发给 AI 前征得同意 | 第一次调用模型前弹出说明：发给哪个服务、发什么（问题、账本片段、附件）。同意记录在本机，可在设置里撤回（审核指南 5.1.2(i)） |
| App 名称 | 不用 “Ledger”（与硬件钱包品牌冲突）。定名 **Bean Ledger**：显示名、小组件、分享扩展和订阅名已改；界面文案里把 Ledger 当产品名的字符串待改；商店名和商标待查 |
| 审核可测 | 内置示例账本（`examples/preview-ledger`），不需要 Key 和账号就能看全功能；给审核员写演示路径 |
| 隐私政策、支持页 | 静态页面，说明数据只在本机，以及 AI 请求经过哪里 |

#### 内置 Linux 的许可证

- 引擎是 iSH 的 ARM64 分支（ShellBox v1.0.55，提交 `5dfc962`）。原来的 `lollipopkit/ShellBox`
  已经 404，同一份源码（含这个提交）在 [OpenMinis/ish-arm64](https://github.com/OpenMinis/ish-arm64)。
- iSH 是 GPL-3.0（后来的贡献同时以 GPL-2.0 授权），附带 `LICENSE.IOS`：版权方承诺，只要在其他方面
  遵守 GPL（提供源码和许可证全文），不追究 GPL 与 App Store 条款冲突这一点。所以上架在许可证上可行。
- 要做的：App 内“开源许可”页列出 iSH 的 GPL 全文和 `LICENSE.IOS`（构建时已拷进 `licenses/`），
  给出 `5dfc962` 的源码地址；为了不依赖第三方仓库一直在线，在我们自己的 releases 里也放一份
  这个提交的源码，和按需下载的根文件系统放在同一个 release。

### P1 内置模型

- 手机上的 PiG 循环不变，新增一个 provider“内置”，endpoint 指向自建中转服务（与现有的
  “自定义兼容端点”走同一条路径）。
- 中转服务（Go）：用 StoreKit 2 签名交易加 App Attest 换取短期令牌，不建账号体系；
  按上游响应的 usage 扣额度并限流；请求不落盘、不记日志；上游模型可替换。
- 定价前先测成本：用真实对话统计每轮的输入/输出 token，算出每个用户的月成本，
  再定免费额度、订阅价和月度额度。
- 自带 Key 保留，移到“助手设置 → 使用自己的 API Key”。
- 补充：在支持 Apple Intelligence 的机型上，用 Foundation Models 处理快速记一笔、交易分类等小任务，
  不消耗额度。

### P2 Onboarding

首屏改为三个入口：

1. **开始记账**（主按钮）：直接进入 AI 开账，用内置模型，先经过 P0 的 AI 同意页。
2. **先看看示例账本**：只读浏览，随时可以“用我自己的数据开始”。
3. **我已有 Beancount 账本**：Git、iCloud、本机文件夹、备份恢复都收在这里。

另外：

- 开账后补一个不依赖 AI 的新手清单：导入第一份账单、记第一笔、开记账提醒。
- BQL、账本文件、Git、诊断等放进“高级”，默认不显示。
- 手动表单向导保留，作为不用 AI 的退路。
- 可选的匿名漏斗统计（默认关闭，只记录到了哪一步，不含账本内容），用来衡量改版效果。

### P3 上架

截图（用现有的截图 UI 测试生成）、商店文案（中英）、审核说明、价格档、海外区上架。

## 不做

- 下载开源模型在手机上本地推理（体积、发热、agent 能力都不够）。
- 首发不上中国大陆区。
