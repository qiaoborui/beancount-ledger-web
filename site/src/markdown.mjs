// The few Markdown forms docs/privacy-ios.md uses: paragraphs, nested bullet
// lists, bold and links. Anything else fails the build instead of leaking
// through as raw Markdown.
const escape = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

function inline(text) {
  const html = escape(text)
    .replace(/\[([^\]]+)\]\((https?:[^)\s]+)\)/g, '<a href="$2">$1</a>')
    .replace(/(^|[\s：])(https?:\/\/[^\s<]+)/g, '$1<a href="$2">$2</a>')
    .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
  if (/\*\*|\]\(/.test(html)) throw new Error(`unsupported Markdown: ${text}`);
  return html;
}

const isCJK = (c) => /[\u2e80-\u9fff\uff00-\uffef]/.test(c);
const isWidePunctuation = (c) => /[\u3000-\u303f\uff00-\uffef]/.test(c);
// A wrapped source line joins with a space, except between Chinese characters
// and after Chinese punctuation.
const join = (a, b) => (isWidePunctuation(a.at(-1)) || (isCJK(a.at(-1)) && isCJK(b[0])) ? a + b : `${a} ${b}`);

export function renderMarkdown(source) {
  const root = { indent: -1, blocks: [] };
  const stack = [root];
  let paragraph = null;
  for (const line of source.split('\n')) {
    if (!line.trim()) { paragraph = null; continue; }
    const indent = line.search(/\S/);
    const text = line.trim();
    if (/^(#|>|\||```|\d+\. )/.test(text)) throw new Error(`unsupported Markdown: ${text}`);
    if (text.startsWith('- ')) {
      while (stack.at(-1).indent >= indent) stack.pop();
      const item = { indent, blocks: [] };
      const blocks = stack.at(-1).blocks;
      if (!blocks.at(-1)?.items) blocks.push({ items: [] });
      blocks.at(-1).items.push(item);
      stack.push(item);
      paragraph = { text: text.slice(2) };
      item.blocks.push(paragraph);
    } else if (paragraph) {
      paragraph.text = join(paragraph.text, text);
    } else {
      while (stack.at(-1).indent >= indent) stack.pop();
      paragraph = { text };
      stack.at(-1).blocks.push(paragraph);
    }
  }
  const html = (blocks) => blocks.map((b) => (b.items
    ? `<ul>${b.items.map((i) => `<li>${html(i.blocks)}</li>`).join('')}</ul>`
    : `<p>${inline(b.text)}</p>`)).join('\n');
  return html(root.blocks);
}
