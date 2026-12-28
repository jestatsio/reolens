// Search in the docs. It loads one file from this website, /docs/search.json,
// when you first use the box. What you type stays in your browser.
(() => {
  const form = document.querySelector('.docs-search');
  const menu = document.querySelector('.docs-menu');
  // Without this script the menu stays open and there is no search box.
  if (matchMedia('(max-width: 899px)').matches) menu.open = false;
  form.hidden = false;
  // On a computer the menu scrolls by itself. Show the page you're on.
  const side = document.querySelector('.docs-side');
  const here = menu.querySelector('[aria-current]');
  if (menu.open && here) side.scrollTop = here.getBoundingClientRect().top - side.getBoundingClientRect().top - side.clientHeight / 2;

  const input = form.querySelector('input');
  const list = form.querySelector('ul');
  const status = form.querySelector('.docs-status');
  let sections;

  const plain = (text) => text.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();

  const decode = (text) => new DOMParser().parseFromString(text, 'text/html').body.textContent;

  async function load() {
    const answer = await fetch('/docs/search.json');
    if (!answer.ok) throw new Error(answer.status);
    return (await answer.json()).map((section) => {
      const text = decode(section.text).replace(/\{%.*?%\}|\{\{.*?\}\}/g, ' ').replace(/\s+/g, ' ').trim();
      const name = decode(section.name);
      return { ...section, name, text, title: plain(section.page + ' ' + name), body: plain(text) };
    });
  }

  function find(query) {
    const words = plain(query).split(/[^\p{L}\p{N}⌘⌃⌥⇧]+/u).filter(Boolean);
    if (!words.length) return [];
    return sections
      .map((section) => {
        let score = 0;
        for (const word of words) {
          if (section.title.includes(word)) score += 10;
          else if (section.body.includes(word)) score += 1;
          else return { score: 0 };
        }
        // The page about it comes before pages that mention it.
        if (plain(section.page).startsWith(plain(query))) score += 5;
        return { section, score, word: words.find((word) => section.body.includes(word)) };
      })
      .filter((hit) => hit.score)
      .sort((a, b) => b.score - a.score)
      .slice(0, 8);
  }

  function excerpt({ section, word }) {
    const at = Math.max(0, word ? section.body.indexOf(word) : 0);
    const from = at < 50 ? 0 : section.text.indexOf(' ', at - 50) + 1;
    return (from ? '… ' : '') + section.text.slice(from, from + 110).trim() + '…';
  }

  async function show() {
    const query = input.value.trim();
    menu.hidden = query !== '';
    if (!query) {
      list.replaceChildren();
      status.textContent = '';
      return;
    }
    try {
      sections ??= await load();
    } catch {
      status.textContent = 'Search didn’t load. Use the list of topics.';
      menu.hidden = false;
      return;
    }
    if (query !== input.value.trim()) return;
    const hits = find(query);
    status.textContent = hits.length ? '' : `Nothing found for “${query}”.`;
    list.replaceChildren(...hits.map((hit) => {
      const link = document.createElement('a');
      const name = document.createElement('strong');
      const text = document.createElement('small');
      link.href = hit.section.url;
      name.textContent = hit.section.name ? `${hit.section.page}: ${hit.section.name}` : hit.section.page;
      text.textContent = excerpt(hit);
      link.append(name, text);
      // A link to a heading on this very page doesn't reload it.
      link.addEventListener('click', () => { input.value = ''; show(); });
      const item = document.createElement('li');
      item.append(link);
      return item;
    }));
  }

  input.addEventListener('input', show);
  form.addEventListener('submit', (event) => {
    event.preventDefault();
    list.querySelector('a')?.click();
  });
  input.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') { input.value = ''; show(); }
  });
})();
