/// The JavaScript a `visual-jsx` program runs on: elements, hooks, queries
/// and the native blocks elements become. The program only ever produces the
/// JSON of a `LedgerAgentVisual`, so it can draw nothing the app does not.
enum LedgerAgentProgramRuntime {
    static let source = #"""
    (() => {
    const G = globalThis;
    const MAX_TICKS = 2000000, MAX_MS = 800, MAX_NODES = 4000, MAX_QUERIES = 40, MAX_PASSES = 20;
    const stringify = JSON.stringify, parse = JSON.parse, now = Date.now;
    let ticks = 0, started = 0, nodes = 0;
    const begin = () => { ticks = 0; nodes = 0; started = now(); };
    const tick = () => {
      if (++ticks > MAX_TICKS || (ticks % 1024 === 0 && now() - started > MAX_MS)) throw new Error("运行太久，可能有停不下来的循环");
      return true;
    };
    const FRAGMENT = "fragment";
    const h = (type, props, ...children) => ({ $el: true, type, props: props || {}, children });

    // Hooks: each component keeps its state by its place in the tree, so it
    // survives redraws and the rest of the program arriving.
    let main = null, instances = new Map(), current = null, cursor = 0, dirty = false;
    const hook = (make) => {
      if (!current) throw new Error("useState 等只能在组件里直接调用");
      const slots = current.slots, index = cursor++;
      if (index >= slots.length) slots.push(make());
      return slots[index];
    };
    const useState = (initial) => {
      const slot = hook(() => {
        const cell = { value: typeof initial === "function" ? initial() : initial };
        cell.set = (next) => {
          const value = typeof next === "function" ? next(cell.value) : next;
          if (!Object.is(value, cell.value)) { cell.value = value; dirty = true; }
        };
        return cell;
      });
      return [slot.value, slot.set];
    };
    const useRef = (initial) => hook(() => ({ current: initial }));
    const useMemo = (make) => make();
    const useCallback = (callback) => callback;

    // Queries: run by the app, read-only; empty with `loading` until then.
    const queries = new Map();
    let waiting = new Set(), failures = new Set();
    const useQuery = (text) => {
      const bql = String(text).trim();
      let entry = queries.get(bql);
      if (!entry) {
        entry = { rows: [], done: false, error: queries.size >= MAX_QUERIES ? "查询太多了" : null };
        if (entry.error) entry.done = true;
        queries.set(bql, entry);
      }
      if (!entry.done) waiting.add(bql);
      if (entry.error) failures.add(entry.error);
      const rows = entry.rows.map((row) => ({ ...row }));
      rows.loading = !entry.done;
      rows.error = entry.error;
      return rows;
    };

    // Elements to blocks.
    const LEAVES = ["chart", "ranking", "table", "compare", "progress", "timeline", "kv", "heatmap", "sankey", "treemap",
      "gauge", "matrix", "transactions", "stats", "actions"];
    const CONTROLS = ["slider", "stepper", "toggle", "picker", "button"];
    const OTHERS = ["visual", "note", "callout", "row", "section", "tabs", "tab", "stat", "item", "action"];
    const name = (type) => type.charAt(0).toUpperCase() + type.slice(1);
    let handlers = new Map(), meta = {};
    const text = (kids) => kids.filter((kid) => typeof kid === "string").join("");
    const blocksOf = (kids) => {
      const blocks = [];
      let run = "";
      const flush = () => { if (run.trim()) blocks.push({ type: "note", text: run }); run = ""; };
      for (const kid of kids) {
        if (typeof kid === "string") run += kid; else { flush(); blocks.push(kid); }
      }
      flush();
      return blocks;
    };
    const render = (node, path) => {
      if (++nodes > MAX_NODES) throw new Error("元素太多");
      if (node === null || node === undefined || typeof node === "boolean" || typeof node === "function") return [];
      if (Array.isArray(node)) return node.flatMap((child, index) => render(child, path + "/" + (child && child.$el && child.props.key != null ? child.props.key : index)));
      if (typeof node !== "object") return [String(node)];
      if (!node.$el) throw new Error("不能直接显示一个对象：" + String(stringify(node)).slice(0, 60));
      const { type, props, children } = node;
      if (typeof type === "function") return component(type, { ...props, children }, path + ":" + type.name);
      if (typeof type !== "string") throw new Error("用了没有定义的组件");
      return host(type.toLowerCase(), props, children, path + ":" + type);
    };
    const component = (type, props, path) => {
      let instance = instances.get(path);
      if (!instance) instances.set(path, instance = { slots: [] });
      const outer = [current, cursor];
      current = instance; cursor = 0;
      let result;
      try { result = type(props); } finally { [current, cursor] = outer; }
      return render(result, path);
    };
    const control = (type, props, kids, path) => {
      const callback = type === "button" ? (props.onClick || props.onPress) : props.onChange;
      if (typeof callback !== "function") throw new Error("<" + name(type) + "> 要写 " + (type === "button" ? "onClick" : "onChange"));
      const out = { type, label: props.label ?? (text(kids) || undefined), unit: props.unit, on: path };
      if (type === "picker") {
        const options = (props.options || []).map((option) =>
          option !== null && typeof option === "object" ? { value: option.value, label: String(option.label ?? option.value) } : { value: option, label: String(option) });
        if (!options.length) throw new Error("<Picker> 要写 options");
        out.options = options.map((option) => option.label);
        out.value = options.findIndex((option) => Object.is(option.value, props.value));
        handlers.set(path, (index) => { if (options[index]) callback(options[index].value); });
        return out;
      }
      if (type === "toggle") out.value = (props.value ?? props.checked) ? 1 : 0;
      if (type === "slider" || type === "stepper") {
        Object.assign(out, { value: Number(props.value), min: Number(props.min ?? 0), max: Number(props.max ?? 100), step: Number(props.step ?? 1) });
      }
      handlers.set(path, type === "toggle" ? (value) => callback(value !== 0) : type === "button" ? () => callback() : callback);
      return out;
    };
    const host = (type, props, children, path) => {
      const kids = render(children, path);
      const { key, children: _, ...rest } = props;
      switch (type) {
        case FRAGMENT: case "div": return kids;
        case "span": case "b": case "strong": return [text(kids)];
        case "p": case "h1": case "h2": case "h3": return [{ type: "note", text: text(kids) }];
        case "visual":
          for (const field of ["title", "subtitle", "unit"]) if (rest[field] != null) meta[field] = String(rest[field]);
          return kids;
        case "note": case "callout": return [{ ...rest, type, text: String(rest.text ?? text(kids)) }];
        case "row": case "section": return [{ ...rest, type, blocks: blocksOf(kids) }];
        case "tab": return [{ type, label: String(rest.label ?? rest.title ?? ""), blocks: blocksOf(kids) }];
        case "tabs": return [{ ...rest, type, tabs: kids.filter((kid) => kid.type === "tab").map(({ label, blocks }) => ({ label, blocks })) }];
        case "stat": case "item": case "action": return [{ ...rest, label: rest.label ?? (text(kids) || undefined), $item: true }];
      }
      if (CONTROLS.includes(type)) return [control(type, props, kids, path)];
      if (!LEAVES.includes(type)) throw new Error("没有 <" + type + "> 这个组件");
      const items = kids.filter((kid) => kid.$item).map(({ $item, ...item }) => item);
      return [items.length ? { ...rest, type, items } : { ...rest, type }];
    };

    let effects = null;
    const effect = (kind, value) => {
      if (!effects) throw new Error(kind + " 只能在 onClick 里调用");
      effects[kind] = String(value);
    };

    let roots = [];
    const Main = () => {
      roots = [];
      const result = main();
      const all = roots.concat(result === undefined ? [] : [result]);
      return all.length || typeof main.app !== "function" ? all : h(main.app, {});
    };
    const draw = () => {
      const output = {};
      try {
        let blocks = [], passes = 0;
        do {
          if (++passes > MAX_PASSES) throw new Error("每次显示都在改状态，停不下来");
          dirty = false; handlers = new Map(); meta = {}; waiting = new Set(); failures = new Set();
          blocks = blocksOf(component(Main, {}, ""));
        } while (dirty);
        for (const failure of failures) blocks.unshift({ type: "callout", tone: "warn", text: "有一项数据没查出来：" + failure });
        output.visual = stringify({ ...meta, blocks });
      } catch (error) {
        output.error = String((error && error.message) || error);
      }
      output.queries = [...waiting];
      return output;
    };

    const bridge = {
      setup: (json) => {
        const { today, currency } = parse(json);
        G.today = today; G.currency = currency;
      },
      load: (program) => { main = program; begin(); return stringify(draw()); },
      answer: (bql, json, error) => {
        const entry = queries.get(bql);
        if (entry) {
          entry.done = true;
          entry.error = error || null;
          if (json) {
            const { columns, rows } = parse(json);
            entry.rows = rows.map((row) => Object.fromEntries(columns.map((column, index) => [column.name, row[index]])));
          }
        }
        begin();
        return stringify(draw());
      },
      send: (handler, value) => {
        begin();
        const did = {};
        let failure = null;
        const callback = handlers.get(handler);
        if (callback) {
          effects = did;
          try { callback(value); } catch (error) { failure = String((error && error.message) || error); } finally { effects = null; }
        }
        const output = draw();
        if (failure) output.error = failure;
        return stringify({ ...output, ...did });
      },
    };

    const trim = (s) => s.includes(".") ? s.replace(/\.?0+$/, "") : s;
    const format = (n, digits) => {
      const [whole, part] = Math.abs(Number(n)).toFixed(digits ?? 2).split(".");
      const grouped = whole.replace(/\B(?=(\d{3})+(?!\d))/g, ",") + (part ? "." + part : "");
      return (Number(n) < 0 ? "-" : "") + (digits == null ? trim(grouped) : grouped);
    };
    const compact = (n) => {
      const size = Math.abs(n);
      return size >= 1e8 ? trim((n / 1e8).toFixed(2)) + "亿" : size >= 1e4 ? trim((n / 1e4).toFixed(2)) + "万" : format(n);
    };
    const shared = { h, __fragment: FRAGMENT, __t: tick, __root: (node) => { roots.push(node); }, __bridge: bridge,
      useState, useRef, useMemo, useCallback, useQuery, format, compact,
      ask: (question) => effect("ask", question), open: (url) => effect("open", url),
      React: Object.freeze({ useState, useRef, useMemo, useCallback, Fragment: FRAGMENT }) };
    for (const type of [...LEAVES, ...CONTROLS, ...OTHERS]) shared[name(type)] = type;
    shared.Kv = shared.KV = "kv"; shared.Fragment = FRAGMENT;
    for (const key of Object.keys(shared)) Object.defineProperty(G, key, { value: shared[key], writable: false, configurable: false });
    // No code from strings: it would skip the loop checks.
    for (const sample of [function () {}, function* () {}, async function () {}, async function* () {}]) {
      Object.defineProperty(Object.getPrototypeOf(sample), "constructor", { value: undefined, writable: false, configurable: false });
    }
    Object.defineProperty(G, "eval", { value: undefined, writable: false, configurable: false });
    Object.defineProperty(G, "Function", { value: undefined, writable: false, configurable: false });
    })();
    """#
}
