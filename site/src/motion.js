// Motion the page can live without: everything is readable with this file
// missing or with reduced motion on. Styles for it are at the end of style.css.
{
  const calm = matchMedia('(prefers-reduced-motion: reduce)');
  const say = document.querySelector('.say');
  const choices = [...say.querySelectorAll('input')];

  // The sentence types itself, then the entry's rows follow (style.css does
  // the timing from --i). The whole sentence stays there for screen readers.
  for (const quote of say.querySelectorAll('blockquote')) {
    const text = quote.textContent;
    const typed = document.createElement('span');
    typed.setAttribute('aria-hidden', 'true');
    // Whole words, so an English word never breaks across two lines.
    let i = 0;
    for (const word of text.split(/(?<=\s)/)) {
      const box = document.createElement('span');
      if (/^[\x20-\x7e]+$/.test(word)) box.className = 'word';
      for (const letter of word) {
        const span = document.createElement('i');
        span.textContent = letter;
        span.style.setProperty('--i', i++);
        box.append(span);
      }
      typed.append(box);
    }
    const spoken = document.createElement('span');
    spoken.className = 'spoken';
    spoken.textContent = text;
    quote.replaceChildren(spoken, typed);
    quote.closest('.entry').style.setProperty('--typed', i);
  }

  // Moves on to the next sentence by itself until someone picks one.
  let timer;
  const stop = () => { clearInterval(timer); timer = undefined; };
  let picked = false;
  say.addEventListener('pointerdown', () => { picked = true; stop(); });
  say.addEventListener('keydown', () => { picked = true; stop(); });
  const next = () => {
    const now = choices.findIndex((choice) => choice.checked);
    choices[(now + 1) % choices.length].checked = true;
  };
  new IntersectionObserver(([entry]) => {
    if (calm.matches) return;
    if (entry.isIntersecting) say.classList.add('play');
    stop();
    if (entry.isIntersecting && !picked) timer = setInterval(next, 8000);
  }, { threshold: 0.45 }).observe(say);

  // Clips play only while on screen; with reduced motion the poster stays.
  const clips = new IntersectionObserver((entries) => {
    for (const { target, isIntersecting } of entries) {
      if (isIntersecting && !calm.matches) target.play().catch(() => {});
      else target.pause();
    }
  }, { threshold: 0.3 });
  document.querySelectorAll('video').forEach((video) => clips.observe(video));
}
