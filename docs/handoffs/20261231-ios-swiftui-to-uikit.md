# iOS 从 SwiftUI 换成 UIKit

- 任务 ID：`20261231-ios-swiftui-to-uikit`
- 状态：active（已暂停，由维护者决定何时继续；页面主体大多已换完，剩下的见“没做的”）
- 最后更新：2026-12-31 +08:00
- 目标：整个 App（`App/LedgerMobile`）换成 UIKit，按模块拆，一个模块一个 PR；外观和行为不变，用模拟器截图对比新旧版。
- 约定：绿了的 UIKit PR 自动合并（维护者 2026-12-31 同意）；不发版、不推 tag；可以参考 FlowDown 的思路和数值，但它是 AGPL，不能抄代码。
- 这次暂停前的最后一个 PR 是交易详情页，和这份文档在一起。

## 已合并

| 模块 | PR |
| --- | --- |
| 流水列表、账户列表、账户详情、对账、搜索结果、待整理 | #943–#948 |
| 更多、设置、提醒/价格/诊断/致谢、存储和备份、周期记账、分类管理、底部标签栏和自定义首页 | #949–#955 |
| 记一笔、分录、日期/标签/确认弹窗、成本与价格 | #956–#958、#960 |
| 事件、附件、分享、选账户 | #961–#966 |
| 预算、现金流、投资、收支分析、概览 | #968–#972 |
| 导入 | #974、#975、#978–#980 |
| 账本库、新建账户、手动开账、首次启动、BQL、时间范围、开账对话的卡片 | #981–#987 |
| Pilot 的小页面、产物、iPad 历史对话栏 | #988、#991、#992 |
| ⌘K 命令面板、Linux 文件、确认账本改动 | #993 |
| 小组件点开的“当天支出” | #994 |
| 交易详情页 | 本 PR |

## 写完了，没编译过，没开 PR

这些分支一条叠一条，最上面那条包含下面全部。它们只在 Linux 容器里过了语法检查、SwiftLint 和文案检查，**从没用 Xcode 编译过**，也没截图对比，所以没有合并。

| 分支 | 内容 | 主要文件 |
| --- | --- | --- |
| `claude/project-thread-samltu-48` | 流水的筛选、添加标签、确认删除弹窗 | `LedgerTransactionSheetKit.swift` |
| `…-49` | iPad 流水的选择栏和批量修改 | `LedgerTransactionBatchKit.swift` |
| `…-50` | 待整理的补分类、选择分类、补商户 | `LedgerPendingSheetKit.swift` |
| `…-51` | iPad 账户页右侧的概览 | `AccountOverviewKit.swift` |
| `…-52` | 搜索的筛选弹窗、标签页、导入文件页 | `GlobalSearchView.swift`、`GlobalSearchController.swift` |
| `…-53` | 流水顶上的“筛选结果”和筛选条件 | `LedgerTransactionListKit.swift` |

接着做的步骤：

1. 把最新的 main 合进 `-53`，在 Mac 上编译一次，一次性找出整叠的编译错误。
2. 从 `-48` 开始，每条分支：修编译错误，和 main 对比截图（浅色、深色、大字号；有 iPad 布局的再看 iPad），跑下面的检查，往上合并到其余分支。
3. 开 PR，base 是 main，用普通合并（merge commit）。下面一条合并后再开上面一条。压缩合并会改提交号，上面的分支就要重新合 main。

## 没做的，按建议顺序

1. iPad 的流水表格（`TransactionTableView.swift`）：现在是系统 `Table`，带排序、多选、键盘命令和右键菜单。换成自己的表格风险最大，是否值得换还没定。
2. 流水页剩下的外围：宽屏表头和页脚、底部的批量操作栏、“继续加载”（`TransactionViews.swift`）。搜索页顶上的输入框和筛选条（`GlobalSearchView.swift`）。
3. Pilot 回答里的图表和控件（`LedgerAgentVisualView.swift`、`LedgerAgentProgramView.swift`）和产物页标题：导出 PDF/PNG 用的是 SwiftUI 的 `ImageRenderer`，它画不出 UIKit 视图。要先改导出方式，否则导出会变空。
4. Pilot 对话页和开账对话的外壳（`LedgerAgentView.swift`、`LedgerSetupView.swift`）。开账正在另外重新设计，先看它定下来没有。
5. 导航栏和最外层（`RootView.swift`、`LedgerShell.swift`、`LedgerSidebar.swift`）。最后做：现在每页都是 SwiftUI 的 `NavigationStack` 和导航栏里装一个 UIKit 主体，弹窗、确认框和跳转也由 SwiftUI 管。

## 换不掉或有意留着的

- 小组件和实时活动只能用 SwiftUI。
- Swift Charts 只有 SwiftUI 版，图表要么嵌在 UIKit 里，要么自己画。
- 开场动画 `LedgerIntroView.swift`、提示条、底部按钮栏、玻璃材质的顶栏、加载中/失败/空白页都有意留在 SwiftUI。

## 写法

- SwiftUI 页面保留状态、弹窗和跳转，把内容算成可比较的值交给 UIKit 画；只有变了的行才重画。
- 列表和表单用 `LedgerUIFormPage`（`LedgerFormKit.swift`），卡片式页面用 `LedgerUICardFormPage`（`LedgerCardFormKit.swift`），大列表继承 `LedgerUIEntriesController`（`LedgerListKit.swift`）。
- 一块自定义内容是一个 `LedgerUIFormContent` 加它的 `LedgerUIFormContentView`：`build` 摆一次，`fill` 画变化，`rebind` 只换动作。动作包在 `LedgerUIFormAction` 里，不参与比较。
- 在 SwiftUI 里单独放一块用 `LedgerUIFormContentHost(content:).id(dynamicTypeSize)`。

## 踩过的坑

- 部署目标是 iOS 17.0。`UIBackgroundConfiguration.listCell()` 要 18，`performPrimaryAction()` 要 17.4，只有 Xcode 编译才报错。
- 属性叫 `tag`、`next`、`select` 会和 `UIView`/`UIResponder` 冲突；两个文件里类型重名也一样，语法检查查不出来。
- `navigationDestination(item:)` 的闭包若读另一个只在闭包里用到的 `@State`，读到的是旧值，推入的页是空的。把整份数据放进 item 里。
- 按基线对齐的 `UIStackView` 只按第一个子视图算高度，用 `LedgerUI.stack`，它补了约束。`.kern: 0` 会关掉字体自带的字距，不需要字距就别设。
- 列表单元格只有最小高度约束时，会停在 52pt 的估算高度。
- 单元格里“左边多行文字、右边金额”要给右列算好的固定宽度，只靠优先级会让左边提前折行。
- UIKit 托管的视图若复制了 App 在后台时的隐私遮挡状态，回到前台会一直是灰块（#973）。
- 一个控件只给一个 accessibility identifier，否则 e2e 会报 `LOCATOR_AMBIGUOUS`。
- 新的中文文案要在 `Localizable.xcstrings` 里加英文。
- PR 的 Gate 变绿不代表 e2e 全过：CI 只跑改动过的 e2e 文件，完整的要到 main 上才跑。各自都绿的两个 PR 合在一起，main 也可能编译不过。

## 怎么跑检查

Linux 容器里只能查语法和 lint，完整编译必须在装了 Xcode 的 Mac 上。CI 慢或 CI 的 Mac 不在线时，可以在维护者的 Mac 上手动跑。**同一时间只开一个模拟器**，一步做完再做下一步，用单独的 worktree，不动维护者自己的 checkout，不用真实账本。

用过的环境：macOS 27.0、Xcode 27.3、iOS 27.2 模拟器，机型是 iPhone 18 Pro 和 iPad Air 13 英寸（M4）。

```bash
git fetch origin
git worktree add ../ledger-uikit origin/claude/project-thread-samltu-53
cd ../ledger-uikit
git merge origin/main
export LEDGER_CI_CACHE=<缓存目录>   # 留着编译结果，下次快很多

# 编译 App 并跑全部单测；改动过的文件警告变多也算失败
IOS_WARNINGS_BASE=$(git rev-parse origin/main) bash .github/scripts/ios-app-check.sh app

# 只跑相关的 e2e；文件名后加 :行号 可以只跑一条
E2E_ARGS="tests/local-ledger.e2e.ts" bash .github/scripts/ios-app-check.sh e2e

# 界面测试，截图写到指定目录
UI_SCREENSHOT_DIR=<截图目录> UI_TESTS_ONLY="PageShotsUITests/testTransactions" bash .github/scripts/ios-app-check.sh ui-tests

# 换 iPad：先关掉 iPhone 模拟器，再在上一条前面加 IOS_SIMULATOR_MODEL=<模拟器名字>

make fix && make verify
```

和旧版对比截图：

1. 开两个 worktree，一个是新版，一个停在 PR 的 base，各用自己的缓存目录。
2. 两边放同一份临时测试，用同样的启动参数和示例数据，拍普通、深色、最大字号、英文。临时测试不提交。
3. 同名截图逐像素比较，再并排看，差 1pt 以内的不管。
4. 长金额、多笔分录、附件这类情况，往沙盒账本里写编造的数据再拍。

容易出错的地方：

- 两次编译或两个 e2e 同时跑会抢同一台模拟器，结果作废。
- e2e 和界面测试编译时不要改 Swift 文件，等日志出现 `Build:` 再改。
- 最大字号要单独看：SwiftUI 会自动缩写金额、缩小和换行，UIKit 不会。
- 半屏弹窗的背景是玻璃，列表行底要透明，全屏时才是白底。
- iPad 两侧的留白要单独对，只看 iPhone 发现不了。
- 界面测试里 `firstMatch` 可能点到另一个文字相同的元素，要按位置挑。
- worktree 放在 `/tmp` 下时，SwiftLint 报了 21 条基线里已有的问题，估计是路径对不上造成的误报，放到别处再跑。
- 没装 gitleaks 的 Mac 上，密钥扫描只能靠 CI。

CI 的几个现象：“Probe the maintainer's Mac” 在那台 Mac 关机时会一直排队，不影响合并；StoreKit 的测试偶尔报 `buyProduct "unknown"`，重跑就过（#928）。

## 交易详情页（本 PR）的结果

- 单测 1663 通过、0 失败、42 跳过；编译没有新警告。
- e2e 53 条，第一遍 52 条通过。`local-ledger` 的“create offline ledger, add a transaction and restart”失败一次：点“写入账本”后没有反应。单独重跑 3 次和整个文件重跑（10 条）都通过，原因没有查清，再出现时值得查。
- 和旧版还剩的差别：最大字号时底部分享按钮的图标跟着放大；英文两行的按钮文字居中，旧版靠左。
- 没查到：“交易来源已变化”的遮罩、隐藏金额时的详情页、源码文字能否选中、从详情页添加附件和问 Pilot、从预算进入详情；iPad 改过留白之后没有重拍深色、最大字号和英文。

## 还要真机或真键盘验证

- 真键盘：⌘K 打开面板、上下键和回车、Esc 关闭、⌘F 聚焦搜索。
- Mac Catalyst 上的窗口和鼠标悬停的底色。
- 真 iPhone 和 iPad 上的滚动手感、玻璃效果。
- 从真的桌面小组件点开“当天支出”，以及它读取中和读取失败的样子。
- Linux 文件页导入文件；确认账本改动页从入账日期、`.bean` 导入和 Pilot 草稿三处进入。

## 顺带发现的旧问题，没有修

都在换 UIKit 之前就有：

- 写入没有付款账户的导入时，报 `parse error: unexpected input`。
- 导入后点“整理 N 笔未分类”，待整理却说都整理好了。
- 有未完成的导入时再打开另一个文件并取消，第一个的核对进度会丢。
- 关闭“解析选项”时偶尔在系统玻璃效果里崩溃。
- 从搜索打开的产物里点 `ledger://` 链接跳到流水时，键盘不收起。
- UI 测试 `testPadAgentHistoryIsOneLeftPanelBesideTheSidebar` 在改动前就失败。
