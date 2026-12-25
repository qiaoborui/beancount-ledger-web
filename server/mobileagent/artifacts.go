package mobileagent

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	"github.com/MichaelKinsy/PiG/agent"
)

const (
	// savedArtifactDir is where the shell keeps the ledger's artifacts,
	// one JSON file per artifact, beside agent-history.
	savedArtifactDir = "agent-artifacts"
	// savedArtifactList bounds one listing.
	savedArtifactList = 40
)

// artifactID is the shape of an artifact's id, and of its file name.
var artifactID = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,47}$`)

// artifactPrompt tells the model when to write an artifact instead of a
// visual, and how to change one it wrote before. The shell saves every
// `artifact` block of a finished reply; the model only reads them back.
const artifactPrompt = `

产物（artifact）：
- 用户要的是以后还会再打开、反复看或继续改的东西（月报、预算表、资产或负债面板、某个专题的分析页、对比页、清单式的小工具），或者说「做一个」「生成一个页面 / 面板 / 报告」「存下来」时，在回复里写一个 artifact 代码块，而不是 visual。App 会把它存成一个产物：对话里显示成一张卡片，点开全屏查看，之后在侧边栏的「产物」里还能打开、看历史版本。
- 格式与 visual 相同，外加 id、title 和一句 summary：
` + "```artifact" + `
{"id":"food-2026","title":"2026 年餐饮支出","summary":"按月、按商户看餐饮花销","subtitle":"数据截至 2026-11-16","unit":"元","blocks":[...]}
` + "```" + `
- id 用小写字母、数字和连字符，最多 48 个字符。新产物用一个不重复的 id。
- 修改已有的产物：沿用原来的 id，App 会存成新版本。不在本次对话里的产物，先用 list_artifacts 找到 id，再用 read_artifact 读出当前内容；回复里要写出改完的完整产物，没改的部分原样保留，不能只写改动。用户说「刷新」「更新数据」时，按原来的结构重新查询再写一遍；实时产物本来就会自动更新，不用重写，可以顺便提议把写死的数字改成实时查询。
- 一次回答最多一个 artifact 代码块。产物可以比 visual 完整：顶层最多 12 个块，用 section、tabs 组织更多内容。
- 实时数据（优先）：产物里的 chart、stats、ranking、treemap、heatmap、table 块可以不写死数字，而是写一条 query（只读 BQL，语法同 run_bql），App 每次显示时重新查询，数据总是最新的。查询里用 {start} 和 {end} 表示 App 当前的时间范围（App 顶部选的本月、本季、本年或自定义范围，{end} 不含当天，写 date >= {start} AND date < {end}），{prev_start}、{prev_end} 是上一个同样长的时间段，{today} 是今天；它们会展开成带引号的日期，不要自己再加引号。标题、subtitle 等文字里写 {period} 显示成时间范围的名字（如 2026年12月）。
  - 用户没有指定固定时间段时，产物一律用 {start}/{end} 跟随 App 的时间范围，用户切换月份时图表跟着变，也适合放到首页；看趋势的图（近几个月）可以用 date < {end} 加上 LIMIT 或 date >= 某个相对的起点。用户明确说了「2025 年」「去年 10 月」这类固定时间段时，才写死日期。
  - 写法：chart 写 query，加 x（标签列，默认第一个文字列）、y（数值列名，或 [{"column":"total","name":"支出","kind":"line"}] 这样的多个系列，默认所有数值列）、by（按这一列拆成多个系列，例如按分类堆叠）；ranking、treemap 写 query，加 label 和 value 列；heatmap 写 query，加 date 和 value 列；table 写 query，columns 按顺序给结果列起中文标题；stats 的每一项可以写 query（取第一行第一个数字）和 compare（同样的查询换成 {prev_start}/{prev_end}，App 自动算 delta），收入这类负数加 "negate":true。unit 按查询的数据写：value 列是估值币种，amount 列是原币，count(*) 写「笔」或「次」。账户路径会自动显示成最后一段并带上链接，全部为负的数值（收入）会自动取正。
  - 写之前先用 run_bql 把每条查询跑通（把占位符换成本月的日期试跑），确认列名对得上。实时块不要再写 labels、series、items 这些数据字段，subtitle 写「{period}」而不是「数据截至某天」。
  - 示例：
` + "```artifact" + `
{"id":"spending-board","title":"支出看板","summary":"本期支出、分类和每天的花销，跟随 App 的时间范围","subtitle":"{period}","unit":"元","blocks":[
 {"type":"stats","variant":"hero","items":[{"label":"本期支出","query":"SELECT sum(value) AS total FROM postings WHERE account LIKE 'Expenses:%' AND date >= {start} AND date < {end}","compare":"SELECT sum(value) AS total FROM postings WHERE account LIKE 'Expenses:%' AND date >= {prev_start} AND date < {prev_end}","better":"lower","deltaLabel":"较上期"},{"label":"本期收入","negate":true,"query":"SELECT sum(value) AS total FROM postings WHERE account LIKE 'Income:%' AND date >= {start} AND date < {end}"}]},
 {"type":"ranking","title":"支出分类","query":"SELECT account, sum(value) AS total FROM postings WHERE account LIKE 'Expenses:%' AND date >= {start} AND date < {end} GROUP BY account ORDER BY total DESC LIMIT 8","label":"account","value":"total"},
 {"type":"chart","kind":"bar","title":"每月支出","query":"SELECT month, sum(value) AS total FROM postings WHERE account LIKE 'Expenses:%' AND date < {end} GROUP BY month ORDER BY month DESC LIMIT 6","x":"month","y":[{"column":"total","name":"支出"}]}]}
` + "```" + `
  - 只有实时块做不到的内容（文字结论、一次性的对比）才写死数字，写死的数字必须来自工具结果，并在 subtitle 写明数据截至哪天。
- 放到首页：用户可以把原生产物放到首页（产物全屏页右上角「…」→「放到首页」），也可以在首页右上角「自定义首页」里调整顺序、加入或移除；首页上的产物按首页顶部选的时间范围实时更新。新做了一个适合常看的产物（看板、月度概览、预算进度）时，在回答末尾用一句话告诉用户可以把它放到首页。用户说「放到首页」「把这个图加到首页」时，直接用 update_app_settings 在 overview.sections 里加上 "artifact:<id>"（产物要已经保存，也就是上一轮或更早写的；本轮刚写的产物要等回答结束才保存，这时请用户点「放到首页」，或者下一轮再加）。HTML 产物不能放到首页。
- 代码块之外只用一两句话说明产物里有什么，不要重复其内容。一次性的问题仍然用 visual、chart 或文字回答。
- 高级产物：原生组件实在画不出来时（自定义交互、计算器、模拟器、特殊图形），可以写 artifact-html 代码块：第一行是 {"id":"...","title":"...","summary":"..."}，下面是页面的 HTML（可含 <style> 和 <script>，不用写 <html>、<head>）。页面在没有网络的沙盒里运行，不能加载任何外部脚本、图片或字体；只能通过 window.ledger.query(bql) 只读查询账本（每次打开都重新查，所以数据总是最新的）。写之前先 load_skill 读 ledger-visuals 技能里的 html.md，并先用 run_bql 把页面里要用的每条查询跑通。能用原生组件做的不要用 HTML。`

// artifactFileV1 is the shell's record of one artifact. Every version keeps
// the block as the reply wrote it, so it reads back exactly.
type artifactFileV1 struct {
	ID        string `json:"id"`
	Title     string `json:"title"`
	Summary   string `json:"summary,omitempty"`
	UpdatedAt string `json:"updatedAt"`
	Versions  []struct {
		Number  int    `json:"number"`
		SavedAt string `json:"savedAt"`
		Spec    string `json:"spec"`
	} `json:"versions"`
}

// artifactShelf reads the artifacts the shell saved beside the ledger.
type artifactShelf struct {
	dir string
}

// openArtifacts locates the ledger's artifacts; a turn without an absolute
// runtime directory has none.
func openArtifacts(runtimeRoot string) *artifactShelf {
	root := strings.TrimSpace(runtimeRoot)
	if root == "" || !filepath.IsAbs(root) {
		return nil
	}
	return &artifactShelf{dir: filepath.Join(root, savedArtifactDir)}
}

func (s *artifactShelf) load(id string) (artifactFileV1, error) {
	var file artifactFileV1
	if !artifactID.MatchString(id) {
		return file, fmt.Errorf("id %q 不是有效的产物 id；用 list_artifacts 查看已有的产物", id)
	}
	data, err := os.ReadFile(filepath.Join(s.dir, id+".json"))
	if errors.Is(err, os.ErrNotExist) {
		return file, fmt.Errorf("没有 id 为 %q 的产物；用 list_artifacts 查看已有的产物", id)
	}
	if err != nil {
		return file, err
	}
	if err := json.Unmarshal(data, &file); err != nil || len(file.Versions) == 0 {
		return file, fmt.Errorf("产物 %q 读不出来", id)
	}
	if file.ID == "" {
		file.ID = id
	}
	return file, nil
}

// exists says whether an artifact with this id is saved.
func (s *artifactShelf) exists(id string) bool {
	_, err := s.load(id)
	return err == nil
}

func (s *artifactShelf) list(raw json.RawMessage) (any, error) {
	var input struct {
		Query string `json:"query"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	query := strings.ToLower(strings.TrimSpace(input.Query))
	entries, err := os.ReadDir(s.dir)
	if errors.Is(err, os.ErrNotExist) {
		return map[string]any{"artifacts": []any{}, "note": "还没有保存过产物"}, nil
	}
	if err != nil {
		return nil, err
	}
	type row struct {
		ID        string `json:"id"`
		Title     string `json:"title"`
		Summary   string `json:"summary,omitempty"`
		UpdatedAt string `json:"updatedAt"`
		Versions  int    `json:"versions"`
	}
	rows := []row{}
	for _, entry := range entries {
		name := entry.Name()
		if !entry.Type().IsRegular() || !strings.HasSuffix(name, ".json") {
			continue
		}
		file, err := s.load(strings.TrimSuffix(name, ".json"))
		if err != nil {
			continue
		}
		if query != "" && !strings.Contains(strings.ToLower(file.ID+" "+file.Title+" "+file.Summary), query) {
			continue
		}
		rows = append(rows, row{ID: file.ID, Title: file.Title, Summary: file.Summary, UpdatedAt: file.UpdatedAt, Versions: len(file.Versions)})
	}
	sort.SliceStable(rows, func(left, right int) bool {
		return historyTime(rows[left].UpdatedAt).After(historyTime(rows[right].UpdatedAt))
	})
	if len(rows) > savedArtifactList {
		rows = rows[:savedArtifactList]
	}
	return map[string]any{"artifacts": rows}, nil
}

func (s *artifactShelf) read(raw json.RawMessage) (any, error) {
	var input struct {
		ID      string `json:"id"`
		Version int    `json:"version"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	file, err := s.load(strings.TrimSpace(input.ID))
	if err != nil {
		return nil, err
	}
	version := file.Versions[len(file.Versions)-1]
	if input.Version > 0 {
		found := false
		for _, candidate := range file.Versions {
			if candidate.Number == input.Version {
				version, found = candidate, true
			}
		}
		if !found {
			return nil, fmt.Errorf("产物 %q 没有第 %d 版，现有 %d 个版本", file.ID, input.Version, len(file.Versions))
		}
	}
	output := map[string]any{"id": file.ID, "title": file.Title, "version": version.Number,
		"versions": len(file.Versions), "savedAt": version.SavedAt}
	// The block goes back as JSON, not as a string of it, so the model edits
	// the structure it wrote.
	var spec any
	if json.Unmarshal([]byte(version.Spec), &spec) == nil {
		output["artifact"] = spec
	} else if header, html, ok := splitHTMLArtifact(version.Spec); ok {
		// An artifact-html block: the header as JSON, the page as text, so
		// the model rewrites the fence the way it wrote it.
		output["format"] = "artifact-html"
		output["artifact"] = header
		output["html"] = html
	} else {
		output["artifact"] = version.Spec
	}
	return output, nil
}

func (s *artifactShelf) tools() []agent.AgentTool {
	return []agent.AgentTool{
		fileTool{name: "list_artifacts", title: "查看产物",
			description: "列出这本账保存的产物（artifact），按更新时间从新到旧：id、标题、一句说明和版本数。要修改或刷新以前做的产物时先用它找 id。",
			parameters: objectParameters(map[string]any{
				"query": map[string]any{"type": "string", "description": "可选关键词，在 id、标题和说明里匹配"},
			}),
			run: s.list},
		fileTool{name: "read_artifact", title: "读取产物",
			description: "按 id 读取一个产物的完整内容（与 artifact 代码块相同的 JSON；高级产物返回 format 为 artifact-html，artifact 是第一行的 JSON，html 是页面），默认最新版本。修改时以它为底稿，改完在回复里写出完整的代码块（artifact 或 artifact-html，与原来相同），沿用同一个 id。",
			parameters: objectParameters(map[string]any{
				"id":      map[string]any{"type": "string", "description": "list_artifacts 返回的产物 id"},
				"version": map[string]any{"type": "integer", "description": "可选，读取第几版；不填是最新版", "minimum": 1},
			}, "id"),
			run: s.read},
	}
}

// splitHTMLArtifact reads an artifact-html block: a first line of JSON with
// id, title and summary, then the page's HTML.
func splitHTMLArtifact(spec string) (map[string]any, string, bool) {
	line, body, found := strings.Cut(strings.TrimSpace(spec), "\n")
	if !found {
		return nil, "", false
	}
	var header map[string]any
	body = strings.TrimSpace(body)
	if json.Unmarshal([]byte(strings.TrimSpace(line)), &header) != nil || !strings.Contains(body, "<") {
		return nil, "", false
	}
	return header, body, true
}
