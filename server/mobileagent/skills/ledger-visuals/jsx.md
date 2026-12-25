# 互动组件：visual-jsx

用户需要自己拨动参数看结果时用：应急金、还贷、储蓄目标、预算试算，或者切换条件看不同的数据。只是展示数据仍然用 visual。代码用 JSX 和 JavaScript 写，App 在沙盒里运行，用原生组件画出来，边写边显示。

## 写法

代码块就是一个组件的函数体：先写状态和计算，再在最外层直接写要显示的元素。不写 import、export，也不写网页标签和样式。

```visual-jsx
const [months, setMonths] = useState(6)
const [cut, setCut] = useState(false)
const monthly = 8200
const saved = 36000
const need = monthly * (cut ? 0.9 : 1) * months
const gap = need - saved
<Visual title="应急金试算" unit="元">
  <Slider label="目标月数" value={months} min={1} max={24} unit="个月" onChange={setMonths} />
  <Toggle label="每月少花 10%" value={cut} onChange={setCut} />
  <Stats variant="hero">
    <Stat label="需要" value={need} />
    <Stat label="已有" value={saved} />
    <Stat label={gap > 0 ? "还差" : "多出"} value={Math.abs(gap)} />
  </Stats>
  <Progress items={[{ label: "完成度", value: saved, target: need }]} better="higher" />
  {gap > 0
    ? <Note>每月存 3,000 元，大约 {Math.ceil(gap / 3000)} 个月补齐。</Note>
    : <Callout tone="good">已经够了。</Callout>}
  <Button label="问问怎么补足" onClick={() => ask("应急金目标是 " + months + " 个月，怎么安排每月存款？")} />
</Visual>
```

## 组件

- 最外层用 `<Visual title subtitle unit>` 包起来。里面最多 12 个块。unit 按数据写：人民币写「元」，其他币种写代码，次数写「次」；单位不同的块或项自己写 unit，没有单位写 `unit=""`。
- 展示：Stats、Chart、Ranking、Table、Compare、Progress、Timeline、Kv、Heatmap、Sankey、Treemap、Gauge、Matrix、Transactions、Actions、Note、Callout。属性名和 visual 里同名块的字段完全一样，例如 `<Chart kind="bar" labels={...} series={[{ name: "支出", values: [...] }]} />`。有 items 的块也可以在里面写 `<Stat>`、`<Item>`。Note 和 Callout 的文字写在标签中间。
- 容器：`<Row>` 并排，`<Section title collapsed>` 折叠，`<Tabs><Tab label="...">…</Tab></Tabs>` 切换。
- 控件，onChange 直接收到新的值，不是事件对象：
  - `<Slider label value min max step unit onChange />` 和 `<Stepper …同上 />`，值是数字；
  - `<Toggle label value onChange />`，值是 true 或 false；
  - `<Picker label value options={[{ label: "三年", value: 36 }]} onChange />`，options 也可以直接写数组；
  - `<Button label onClick />`。

## 能用的函数

- `useState`、`useMemo`、`useRef`，规则同 React。没有 useEffect、定时器、fetch、document。
- `useQuery(bql)`：只读查询账本，返回行对象的数组，列名就是键，例如 `rows[0].total`，金额是主单位（不是分），value 列的币种就是 `currency`，amount 列是原币。查询没回来之前 App 会等，不用自己写加载状态；结果可能是空数组，取第一行要写 `rows[0]?.total ?? 0`。写之前先用 run_bql 跑通同一条查询。日期写死成具体的日期，这样以后再看，数字还对得上文字。
- `format(n, 小数位)`（1,820.5）、`compact(n)`（1.2万）、`today`（yyyy-mm-dd）、`currency`。
- `ask(问题)` 把追问发给助手，`open("ledger://...")` 打开账本页面，都只能在 Button 的 onClick 里调用。

## 带查询的示例

```visual-jsx
const [top, setTop] = useState(5)
const rows = useQuery("SELECT account, sum(value) AS total FROM postings WHERE account LIKE 'Expenses:%' AND date >= '2026-10-01' AND date < '2026-11-01' GROUP BY account ORDER BY total DESC LIMIT 20")
const all = rows.reduce((sum, row) => sum + row.total, 0)
const shown = rows.slice(0, top).map(row => ({ label: row.account.split(":").pop(), value: row.total, link: "ledger://accounts?account=" + row.account }))
<Visual title="10 月支出分类" unit="元">
  <Picker label="显示" value={top} options={[{ label: "前 5 名", value: 5 }, { label: "前 10 名", value: 10 }]} onChange={setTop} />
  <Ranking items={shown} total={all} />
  <Note variant="muted">一共 {format(all)} 元。</Note>
</Visual>
```

循环和计算量有上限，运行太久会被停下。画不出来时 App 会把原因告诉你，按原因改。
