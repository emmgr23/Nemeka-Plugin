// Microcontrollers: the hand and Nemeka use the same board. What it knows lives in the program; the page draws it.
import { call, onTool, showing, say, reveal } from '/nemeka/kit.js';

const $ = (q) => document.querySelector(q);
const main = $('main'), menu = $('#menu');
let state = { boards: [], away: [], packs: [], libraries: [], updates: [], projects: [], notes: [], choices: [], speeds: [] }, live = {}, rev = '', since = 0, shownBoard = null;
let tab = recall('tab') ?? 'monitor', plotting = false, follow = true, lines = [], partial = '', saidID = null, found = null, opened = null, asking = false, soon = false, was = '';

function recall(k) { try { return sessionStorage.getItem(k); } catch { return null; } }
function keep(k, v) { try { sessionStorage.setItem(k, v); } catch {} }

// MARK: Small tools

function h(tag, props = {}, ...inside) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v === undefined || v === null) continue;
    if (k.startsWith('aria')) { el.setAttribute(k, String(v)); continue; }
    if (v === false) continue;
    if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'class') el.className = v;
    else if (k in el) el[k] = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  el.append(...inside.flat().filter((x) => x !== null && x !== undefined && x !== false));
  return el;
}
const icon = (name) => { const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), u = document.createElementNS('http://www.w3.org/2000/svg', 'use'); u.setAttribute('href', '#i-' + name); s.append(u); return s; };
const button = (text, act, props = {}) => h('button', { onclick: act, ...props }, text);
const tool = (name, title, act, props = {}) => h('button', { class: 'icon', title, 'aria-label': title, onclick: act, ...props }, icon(name));
const ago = (ms) => {
  if (!ms) return '';
  const s = (Date.now() - ms) / 1000, f = new Intl.RelativeTimeFormat('en', { numeric: 'auto' });
  for (const [unit, n] of [['year', 31536000], ['month', 2592000], ['week', 604800], ['day', 86400], ['hour', 3600], ['minute', 60]]) if (s >= n) return f.format(-Math.floor(s / n), unit);
  return 'just now';
};
const newer = (a, b) => !!a && !!b && a.localeCompare(b, 'en', { numeric: true }) > 0;
const all = () => [...state.boards, ...state.away];
const board = () => all().find((b) => b.key === live.board);

// MARK: Talking with the program

async function ask(what, args = {}) {
  const wanted = shownBoard;
  const r = await call('page', { ...(what ? { do: what } : {}), ...args, seen: rev, since, ...(wanted ? { board: wanted } : {}) });
  take(r);
  return r.answer;
}

function take(r) {
  const before = live;
  live = r.live;
  const changed = r.rev !== rev;
  if (r.state) state = r.state;
  rev = r.rev;
  if (live.board !== shownBoard) { lines = []; partial = ''; since = 0; shownBoard = live.board; }
  const s = live.serial;
  if (s && live.board === shownBoard) {
    if (s.fresh) lines = [];
    lines.push(...s.lines); if (lines.length > 3000) lines.splice(0, lines.length - 3000);
    partial = s.partial; since = s.next;
  }
  head();
  if (changed || tab !== was || JSON.stringify([before.debug, before.serial?.open, before.serial?.canRead, before.serial?.empty, before.serial?.baud, before.checking, before.busy]) !== JSON.stringify([live.debug, s?.open, s?.canRead, s?.empty, s?.baud, live.checking, live.busy])) draw();
  else if (tab === 'monitor' && s && (s.lines.length || before.serial?.partial !== s.partial)) more(s);
  tell();
}

async function pulse() {
  clearTimeout(soon);
  if (!asking && document.visibilityState === 'visible') {
    asking = true;
    try { await ask(); $('#said').dataset.lost && quiet(); } catch (e) { note(e.message, true); $('#said').dataset.lost = '1'; }
    asking = false;
  }
  soon = setTimeout(pulse, document.visibilityState !== 'visible' ? 1500 : live.busy || (tab === 'monitor' && board()?.plugged) || tab === 'debugger' ? 300 : 1200);
}
/** A gesture: done, then seen at once. */
const go = (what, args) => ask(what, args).then((a) => { pulse(); return a; }).catch((e) => note(e.message, true));

// What Nemeka knows of the page: “this board” means something.
function tell() {
  const b = board();
  showing(`Tab: ${tab}. Board: ${b ? `${b.name}${b.port ? ' on ' + b.port : ', not plugged in'}` : 'none'}.${live.busy ? ` ${live.busy}…` : ''}${tab === 'projects' && opened ? ` Project open: ${opened}.` : ''}`).catch(() => {});
}

function note(text, bad = false) { const s = $('#said'); s.hidden = false; s.className = bad ? 'bad' : ''; s.firstElementChild.textContent = text; }
function quiet() { const s = $('#said'); s.hidden = true; delete s.dataset.lost; }

// MARK: The top

function head() {
  const b = board(), w = $('#which');
  w.children[0].className = 'dot' + (b?.plugged ? b.reading ? ' wait' : ' on' : '');
  w.children[1].textContent = b?.name ?? 'No board';
  w.children[2].textContent = b ? b.reading ? 'reading the chip…' : b.plugged ? b.chip?.memory || b.port.replace('/dev/cu.', '') : 'not plugged in' : 'plug one in over USB';
  for (const t of document.querySelectorAll('nav button')) t.setAttribute('aria-selected', t.dataset.tab === tab);
  const work = $('#work'); work.hidden = !live.busy;
  if (live.busy) { work.children[1].textContent = live.busy; work.children[2].textContent = /[A-Za-z0-9]/.test(live.progress) ? live.progress : ''; }
  if (live.said?.id && live.said.id !== saidID) { if (saidID !== null || live.said.id === 1) note(live.said.text, live.said.failed); saidID = live.said.id; } else if (saidID === null) saidID = live.said?.id ?? 0;
  if (live.problem && live.problem !== head.problem) note(live.problem, true);
  head.problem = live.problem;
}

function pop(from, ...inside) {
  menu.replaceChildren(...inside.flat().filter(Boolean));
  menu.showPopover(); menu.style.left = menu.style.top = '0';
  const r = from.getBoundingClientRect(), m = menu.getBoundingClientRect();
  menu.style.left = Math.max(8, Math.min(r.left, innerWidth - m.width - 8)) + 'px';
  menu.style.top = (r.bottom + 4 + m.height > innerHeight - 8 ? Math.max(8, r.top - m.height - 4) : r.bottom + 4) + 'px';
}
const shut = () => menu.hidePopover();

$('#which').onclick = (e) => {
  const row = (b) => h('button', { onclick: () => { shut(); go('choose', { key: b.key }); } }, h('i', { class: 'dot' + (b.plugged ? ' on' : '') }), b.name, h('small', {}, b.plugged ? b.port.replace('/dev/cu.', '') : ago(b.seen)));
  pop(e.currentTarget, state.boards.length ? state.boards.map(row) : h('p', {}, 'Nothing plugged in.'), state.away.length ? [h('hr'), h('p', {}, 'Seen before'), ...state.away.map(row)] : []);
};
for (const t of document.querySelectorAll('nav button')) t.onclick = () => { tab = t.dataset.tab; keep('tab', tab); head(); draw(); pulse(); };
$('nav').onkeydown = (e) => {
  const list = [...document.querySelectorAll('nav button')], i = list.indexOf(document.activeElement), step = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
  if (step && i >= 0) { const n = list[(i + step + list.length) % list.length]; n.focus(); n.click(); }
};
$('#said button').onclick = quiet;

// MARK: The pages

const none = (picture, title, text, ...more) => h('div', { class: 'none' }, icon(picture), h('h1', {}, title), h('p', { class: 'quiet' }, text), ...more);

function draw() {
  // Someone is typing or choosing: the page waits for them.
  const at = document.activeElement;
  if (tab === was && at && main.contains(at) && ['INPUT', 'SELECT'].includes(at.tagName) && !(at.tagName === 'INPUT' && tab === 'monitor')) return;
  const typing = tab === 'monitor' && at?.id === 'line' ? at.value : null, down = $('.page')?.scrollTop ?? 0, same = tab === was;
  main.replaceChildren(...[pages[tab]()].flat());
  was = tab;
  if (same && $('.page')) $('.page').scrollTop = down;
  if (tab === 'monitor') { const i = $('#line'); if (i && typing !== null) { i.value = typing; i.focus(); } if (plotting) plot(); else if (follow) bottom(); }
}

const pages = {
  monitor() {
    const b = board(), s = live.serial;
    if (!b?.plugged && !lines.length) return none('cable', b ? `Plug in ${b.name}` : 'Plug a board in', 'With a USB data cable. Some cables only charge. It is recognised by itself.');
    const out = h('div', { class: 'out can', role: 'log', 'aria-label': 'What the board prints', tabIndex: 0, onscroll: scrolled }, lines.map(line), h('div', { id: 'partial' }, partial));
    if (s?.problem) out.append(h('div', { class: 'bad' }, s.problem));
    return [
      h('div', { class: 'bar' },
        h('select', { title: 'Serial speed', 'aria-label': 'Serial speed', onchange: (e) => go('target', { baud: +e.target.value }) }, state.speeds.map((v) => h('option', { value: v, selected: v === (s?.baud ?? b?.target.baud) }, `${v} baud`))),
        h('span', { class: 'at' }, b?.port?.replace('/dev/cu.', '') ?? 'not plugged in'), h('span', { class: 'grow' }),
        tool(s?.canRead === false ? 'hidden' : 'eye', s?.canRead === false ? 'Hidden from Nemeka. Click to let it read.' : 'Nemeka reads what the board prints. Click to hide it.', () => go('canRead', { on: s?.canRead === false }), { class: 'icon' + (s?.canRead === false ? '' : ' seen') }),
        tool('plot', 'Draw the numbers the board prints', () => { plotting = !plotting; draw(); }, { 'aria-pressed': plotting }),
        tool('reset', 'Restart the board', () => go('reset'), { disabled: !s?.open }),
        tool('copy', 'Copy everything', copy, { disabled: !lines.length }),
        tool('clear', 'Clear. The board keeps running.', () => go('clear'), { disabled: !lines.length })),
      plotting ? plotPage() : out,
      h('form', { class: 'say', onsubmit: (e) => { e.preventDefault(); const i = $('#line'); if (i.value) go('send', { line: i.value }); i.value = ''; follow = true; } },
        h('i', {}, '›'), h('input', { id: 'line', placeholder: s?.open ? 'Send a line to the board' : 'The port is closed', disabled: !s?.open, autocomplete: 'off', spellcheck: false, 'aria-label': 'Send a line to the board' }),
        b?.plugged && !s?.open && button('Open', () => go('open'))),
    ];
  },

  board() {
    const b = board();
    if (!b) return none('chip', 'No board yet', 'Plug one in with a USB data cable. Its chip, its memory and its settings are read by themselves.');
    const t = b.target, set = (o) => go('target', o), row = (k, v, mono) => v ? [h('dt', {}, k), h('dd', { class: 'can' + (mono ? ' mono' : '') }, v)] : [];
    const others = Object.entries(t.options).filter(([k]) => !['CDCOnBoot', 'EraseFlash'].includes(k)).map(([k, v]) => `${k}=${v}`).join(' · ');
    return h('div', { class: 'page' },
      h('div', { class: 'group' },
        h('dl', { class: 'facts' }, row('Chip', b.chip?.name), row('Seen as', !b.chip && (b.as || b.usb)), row('Memory', b.chip?.memory), row('MAC', b.chip?.mac, true), row('Port', b.port, true), row('USB', b.usb, true),
          row('Program', b.program && `${b.program}, ${ago(b.programAt)}`), row('Last seen', !b.plugged && ago(b.seen))),
        b.problem && h('p', { style: 'margin-top:12px;color:var(--color-text-danger)' }, b.problem),
        h('div', { class: 'actions' },
          b.plugged && b.esp && button(b.reading ? 'Reading…' : b.chip ? 'Read the chip again' : 'Read the chip', () => go('identify'), { disabled: b.reading || !state.esptool, title: state.esptool ? 'Restarts the board to read its chip and its memory' : 'Install the ESP32 boards first, in Library' }),
          !b.plugged && button('Forget this board', () => go('forget', { key: b.key }), { class: 'stop' }))),
      h('div', { class: 'group' },
        h('p', { class: 'quiet' }, 'Chosen for you. Change anything.'),
        h('div', { class: 'form' },
          h('span', {}, 'Board'), h('select', { 'aria-label': 'Board', onchange: (e) => { e.target.blur(); set({ fqbn: e.target.value }); } }, (state.choices.some((c) => c[0] === t.fqbn) ? state.choices : [...state.choices, [t.fqbn, t.fqbn]]).map(([v, n]) => h('option', { value: v, selected: v === t.fqbn }, n))),
          h('span', {}, 'Serial speed'), h('select', { 'aria-label': 'Serial speed', onchange: (e) => { e.target.blur(); set({ baud: +e.target.value }); } }, (state.speeds.includes(t.baud) ? state.speeds : [...state.speeds, t.baud]).map((v) => h('option', { value: v, selected: v === t.baud }, String(v)))),
          t.cdc && [h('span', {}, 'USB serial'), h('label', {}, h('input', { type: 'checkbox', checked: t.options.CDCOnBoot === 'cdc', onchange: (e) => { e.target.blur(); set({ cdc: e.target.checked }); } }), 'On as soon as it starts')],
          t.fqbn.startsWith('esp32:') && [h('span', {}, 'Erase'), h('label', { title: 'Its saved settings and files go too. Useful when a board behaves strangely after another program.' }, h('input', { type: 'checkbox', checked: t.options.EraseFlash === 'all', onchange: (e) => { e.target.blur(); set({ erase: e.target.checked }); } }), 'Everything, before each upload')],
          others && [h('span', {}, 'Options'), h('span', { class: 'mono can', style: 'color:inherit' }, others)]),
        b.edited && b.plugged && h('div', { class: 'actions' }, button('Back to the detected settings', () => go('detected')))));
  },

  debugger() {
    const d = live.debug ?? { state: 'off' }, start = (text) => button(text, () => go('debug'), { class: 'main' });
    if (d.state === 'off' || d.state === 'failed') {
      const why = d.cannot ?? d.why;
      return none('bug', why ? 'Not now' : 'Inside the program, while it runs', why ?? 'Stop it anywhere, see the line it is on and what its variables hold. Starting restarts the board.', !d.cannot && start(d.why ? 'Try again' : 'Start'));
    }
    const on = d.state === 'running', bar = h('div', { class: 'bar', style: 'border-bottom:1px solid var(--line);gap:8px' }, h('i', { class: 'dot ' + (on ? 'on' : 'wait') }),
      h('span', { class: 'grow', style: 'overflow:hidden;text-overflow:ellipsis;white-space:nowrap' }, d.state === 'starting' ? 'Connecting to the board…' : on ? `Running${d.program ? ' · ' + d.program : ''}` : `Paused${d.at ? ' · ' + d.at : ''}`),
      on && button('Pause', () => go('pause'), { class: 'main' }), d.state === 'paused' && button('Continue', () => go('continue'), { class: 'main' }), button('Stop', () => go('endDebug'), { class: 'stop' }));
    if (d.state !== 'paused') return [bar, none('bug', on ? 'The program is running' : 'One moment', on ? 'Pause it to see where it is.' : 'The board restarts.')];
    return [bar, h('div', { class: 'page' },
      !d.program && h('p', { class: 'quiet', style: 'margin-top:14px' }, 'Only addresses: this program was not sent from here. Send one of your projects to see its lines and its variables.'),
      h('h2', {}, 'Variables'), h('div', { class: 'vars can' }, d.variables.length ? d.variables.map(([n, v, t]) => h('div', {}, h('span', { class: 'n' }, n), h('span', { title: v }, v), h('span', { class: 't' }, t))) : h('span', { class: 'quiet' }, 'None in this function.')),
      h('h2', {}, 'How it got there'), h('div', { class: 'stack can' }, d.frames.map(([f, p]) => h('div', {}, f === '??' ? p : `${f}() · ${p}`))))];
  },

  projects() {
    const b = board(), busy = !!live.busy;
    if (!state.projects.length) return none('chip', 'No project yet', 'Say what your board should do. Nemeka writes the program, and it stays here.', button('Say it', () => say('With my board, ').catch((e) => note(e.message, true)), { class: 'main' }));
    return h('div', { class: 'page' },
      h('h2', {}, 'Projects'),
      h('div', { class: 'list' }, state.projects.flatMap((p) => [
        h('div', {}, h('div', { class: 'what open', role: 'button', tabIndex: 0, 'aria-expanded': opened === p.name, onclick: () => code(p.name), onkeydown: (e) => { if (e.key === 'Enter') code(p.name); } }, h('b', {}, p.name), h('small', {}, `Changed ${ago(p.changed)}${b?.program === p.name ? ` · on ${b.name}` : ''}`)),
          button(b?.plugged ? 'Send' : 'Build', () => go(b?.plugged ? 'flash' : 'build', { project: p.name }), { disabled: busy || !b, title: b?.plugged ? `Build it and send it to ${b.name}. It replaces the program on the board.` : 'Check that it still builds' })),
        opened === p.name && h('pre', {}, code.text ?? '…')])),
      state.notes.length > 0 && [h('h2', {}, 'What Nemeka learned about your boards'), h('div', { class: 'list' }, state.notes.flatMap((n) => [
        h('div', {}, h('div', { class: 'what open', role: 'button', tabIndex: 0, 'aria-expanded': opened === 'note:' + n, onclick: () => read(n), onkeydown: (e) => { if (e.key === 'Enter') read(n); } }, h('b', {}, n))),
        opened === 'note:' + n && h('pre', {}, code.text ?? '…')]))],
      h('div', { class: 'foot' }, h('span', { class: 'grow' }), button('Show in Finder', () => reveal('Projects').catch(() => reveal()).catch((e) => note(e.message, true)))));
  },

  library() {
    const busy = !!live.busy, up = state.updates;
    const put = (kind, id, version) => go('install', { kind, id, ...(version ? { version } : {}) });
    const row = (kind, id, name, about, p) => h('div', {}, h('div', { class: 'what' }, h('b', {}, name), h('small', {}, p.before ? [`Before: ${p.before} · `, button('Go back', () => put(kind, id, p.before), { class: 'link', disabled: busy })] : about)),
      p.version && newer(p.latest, p.version) && h('span', { class: 'state new' }, `${p.latest} is out`),
      p.version ? h('button', { class: 'version', disabled: busy, title: `Another version of ${name}`, onclick: (e) => versions(e.currentTarget, kind, id, name, p.version, put) }, p.version, icon('down')) : button('Install', () => put(kind, id), { disabled: busy }));
    return h('div', { class: 'page' },
      up.length > 0 && h('div', { class: 'banner' }, h('div', {}, h('b', {}, up.length === 1 ? '1 update' : `${up.length} updates`), h('small', {}, up.map((u) => `${u.name} ${u.to}`).join(' · '))), button('Later', () => go('later'), { class: 'stop', title: 'Until a newer one comes out' }), button('Update', () => go('updateAll'), { disabled: busy, title: 'The versions you have now are remembered: “Go back” puts them back' })),
      state.spare && h('div', { class: 'banner' }, h('div', {}, h('b', {}, `${state.spare} can go`), h('small', {}, `Tools of chips you do not have, and installers already opened. They come back by themselves the day a board needs them.`)), button('Make room', () => go('free'), { disabled: busy })),
      h('h2', {}, 'Boards'),
      h('div', { class: 'list' },
        !state.cli && h('div', {}, h('div', { class: 'what' }, h('b', {}, 'Arduino CLI'), h('small', {}, 'Builds and sends, about 40 MB. Comes with the first board.')), button('Install', () => put('cli'), { disabled: busy })),
        state.packs.map((p) => row('core', p.id, p.name, p.installed ? newer(p.latest, p.installed) ? 'Pick any version' : 'Up to date' : p.size, { ...p, version: p.installed })),
        h('div', {}, h('div', { class: 'what' }, h('b', {}, 'ESP-IDF'), h('small', {}, state.idf?.version ? `${state.idf.version}, ready` : `Only for projects made with it, ${state.idf?.size}`)),
          state.idf?.version ? button('Remove', (e) => sure(e.currentTarget, 'Projects made with ESP-IDF will not build until it is installed again.', () => go('remove', { kind: 'idf' })), { class: 'stop', disabled: busy }) : button('Install', () => put('idf'), { disabled: busy }))),
      h('h2', {}, 'Libraries'),
      h('form', { class: 'find', onsubmit: search }, icon('find'), h('input', { id: 'q', placeholder: 'Search the Arduino libraries', value: found?.q ?? '', 'aria-label': 'Search the Arduino libraries', disabled: !state.cli, autocomplete: 'off', spellcheck: false }), found && button('Clear', () => { found = null; draw(); }, { type: 'button', class: 'link' })),
      found && h('div', { class: 'list', style: 'margin-bottom:14px' }, found.waiting ? h('div', { class: 'quiet' }, 'Searching…') : !found.list?.length ? h('div', { class: 'quiet' }, 'Nothing by that name.') : found.list.map((l) => h('div', {}, h('div', { class: 'what' }, h('b', {}, l.name), h('small', { title: l.about }, l.about)), h('span', { class: 'state' }, l.latest),
        state.libraries.some((x) => x.name === l.name) ? h('span', { class: 'state' }, 'Installed') : button('Install', () => put('lib', l.name), { disabled: busy })))),
      state.libraries.length ? h('div', { class: 'list' }, state.libraries.map((l) => row('lib', l.name, l.name, l.about, l))) : !found && h('p', { class: 'quiet' }, 'None yet. Nemeka adds the ones a program needs, after asking.'),
      h('div', { class: 'foot' }, h('span', {}, live.checking ? 'Looking for updates…' : state.checked ? `Checked ${ago(state.checked)}` : ''), state.cli && !live.checking && button('Check now', () => go('check'), { class: 'link' }), h('span', { class: 'grow' }), h('span', {}, state.size)));
  },
};

// MARK: Their gestures

const kind = (t) => t.startsWith('● ') || t.startsWith('↳') || t.startsWith('  ↳') ? 'me' : t.startsWith('› ') ? 'sent' : /^E \(|^Guru Meditation|panic/.test(t) ? 'bad' : '';
const line = (t) => h('div', { class: kind(t) }, t);
const bottom = () => { const o = $('.out'); if (o) o.scrollTop = o.scrollHeight; };
function more(s) {
  if (plotting) return plot();
  const out = $('.out'), end = $('#partial');
  if (!out || !end) return draw();
  if (s.fresh) for (const el of [...out.children]) if (el !== end) el.remove();
  end.before(...s.lines.map(line)); end.textContent = partial;
  while (out.children.length > 3002) out.firstElementChild.remove();
  if (follow) bottom();
}
function scrolled(e) {
  const o = e.target, end = o.scrollHeight - o.scrollTop - o.clientHeight < 30;
  if (end) follow = true; else if (o.scrollTop < (o.was ?? 0) - 1) follow = false;
  o.was = o.scrollTop;
  const there = $('.latest');
  if (follow) there?.remove(); else if (!there) main.append(button('Latest', () => { follow = true; bottom(); }, { class: 'latest' }));
}
async function copy() {
  const text = await ask('transcript'), t = h('textarea', { value: text, style: 'position:fixed;opacity:0' });
  document.body.append(t); t.select(); document.execCommand('copy'); t.remove();
  const b = [...document.querySelectorAll('.bar .icon')].find((x) => x.title.startsWith('Copy')); b?.replaceChildren(icon('check')); setTimeout(() => b?.replaceChildren(icon('copy')), 1200);
}
async function code(name) { opened = opened === name ? null : name; code.text = null; draw(); if (opened) { code.text = await ask('code', { project: name }); draw(); } tell(); }
async function read(name) { opened = opened === 'note:' + name ? null : 'note:' + name; code.text = null; draw(); if (opened) { code.text = await ask('note', { name }); draw(); } }
async function search(e) { e.preventDefault(); const q = $('#q').value.trim(); if (!q) return; $('#q').blur(); found = { q, waiting: true }; draw(); try { found = { q, list: await ask('search', { q }) }; } catch (x) { found = null; note(x.message, true); } draw(); }
function sure(from, text, act) { pop(from, h('p', {}, text), h('button', { class: 'danger', onclick: () => { shut(); act(); } }, 'Remove')); }
async function versions(from, kind, id, name, now, put) {
  pop(from, h('p', {}, 'Reading the versions…'));
  const list = await ask('versions', { kind, id }).catch(() => []);
  if (!menu.matches(':popover-open')) return;
  pop(from, list.length ? list.map((v, i) => h('button', { class: 'mono', onclick: () => { shut(); if (v !== now) put(kind, id, v); } }, v, h('small', {}, v === now ? 'installed' : i === 0 ? 'newest' : ''))) : h('p', {}, 'No version found. Check for updates, then try again.'),
    h('hr'), h('button', { class: 'danger', onclick: () => sure(from, `Projects that use ${name} will not build until it is installed again.`, () => go('remove', { kind, id })) }, 'Remove…'));
}

// MARK: The plotter. “23.4 50”, “temp:23.4,hum:50”, “brightness 48”: one line, one point of each curve.

const HUES = ['#338ced', '#e76624', '#00a888', '#d28e05', '#e24d8b'];
function numbers(text) {
  const t = text.split(/[\s,]+/).filter(Boolean), num = (x) => /^[+-]?(\d+\.?\d*|\.\d+)(e[+-]?\d+)?$/i.test(x) ? +x : null;
  if (!t.length || t.length > 12) return null;
  if (t.length === 2 && num(t[0]) === null && !t[0].includes(':') && num(t[1]) !== null) return [[t[0], num(t[1])]];
  const out = [];
  for (const [i, x] of t.entries()) { const c = x.lastIndexOf(':'), v = num(x.slice(c + 1)); if (v === null || c === 0) return null; out.push([c > 0 ? x.slice(0, c) : String(i + 1), v]); }
  return out;
}
const plotPage = () => h('div', { class: 'plot' }, h('div', { class: 'legend' }), h('canvas', { 'aria-label': 'The numbers the board prints', role: 'img', onpointermove: (e) => { plot.at = e.offsetX; plot(); }, onpointerleave: () => { plot.at = null; plot(); } }), h('div', { class: 'tip', hidden: true }));
function plot() {
  const canvas = $('.plot canvas'); if (!canvas) return;
  const rows = lines.map(numbers).filter(Boolean).slice(-300), here = new Set(rows.flat().map(([n]) => n)), names = (plot.names = [...(plot.names ?? []).filter((n) => here.has(n) || lines.length > 1), ...[...here].filter((n) => !plot.names?.includes(n))]), shown = names.slice(0, HUES.length);
  $('.legend').replaceChildren(...shown.map((n, i) => { const last = rows.findLast((r) => r.some((p) => p[0] === n))?.find((p) => p[0] === n)?.[1]; return h('span', {}, h('i', { style: `background:${HUES[i]}` }), n, h('b', {}, last === undefined ? '' : String(last))); }), names.length > shown.length ? h('span', {}, `and ${names.length - shown.length} more, in the text`) : '');
  const w = canvas.clientWidth, ht = canvas.clientHeight, d = devicePixelRatio, pen = canvas.getContext('2d');
  canvas.width = w * d; canvas.height = ht * d; pen.scale(d, d); pen.font = '11px ' + getComputedStyle(document.body).fontFamily;
  const tip = $('.tip'); tip.hidden = true;
  if (rows.length < 2) { pen.fillStyle = '#a0a0a5'; pen.textAlign = 'center'; pen.fillText('Waiting for numbers, one line at a time: “23.4 50” or “temp:23.4, hum:50”.', w / 2, ht / 2); return; }
  const values = rows.flat().filter(([n]) => shown.includes(n)).map((p) => p[1]); let lo = Math.min(...values), hi = Math.max(...values);
  if (lo === hi) { lo -= 1; hi += 1; }
  const raw = (hi - lo) / 4, mag = 10 ** Math.floor(Math.log10(raw)), step = [1, 2, 2.5, 5, 10].map((k) => k * mag).find((k) => k >= raw);
  lo = Math.floor(lo / step) * step; hi = Math.ceil(hi / step) * step;
  const label = (v) => +v.toPrecision(6) + '', left = Math.max(pen.measureText(label(lo)).width, pen.measureText(label(hi)).width) + 10, x = (i) => left + (i / (rows.length - 1)) * (w - left - 6), y = (v) => 8 + (1 - (v - lo) / (hi - lo)) * (ht - 16);
  pen.lineWidth = 1; pen.textAlign = 'right'; pen.textBaseline = 'middle';
  for (let v = lo; v <= hi + step / 2; v += step) { pen.strokeStyle = '#2a2a2e'; pen.beginPath(); pen.moveTo(left, Math.round(y(v)) + .5); pen.lineTo(w, Math.round(y(v)) + .5); pen.stroke(); pen.fillStyle = '#7f7f86'; pen.fillText(label(v), left - 7, y(v)); }
  pen.lineWidth = 2; pen.lineJoin = 'round'; pen.lineCap = 'round';
  shown.forEach((n, k) => { pen.strokeStyle = HUES[k]; pen.beginPath(); let on = false; rows.forEach((r, i) => { const p = r.find((q) => q[0] === n); if (!p) return; on ? pen.lineTo(x(i), y(p[1])) : pen.moveTo(x(i), y(p[1])); on = true; }); pen.stroke(); });
  if (plot.at === null || plot.at === undefined || plot.at < left) return;
  const i = Math.round(((plot.at - left) / (w - left - 6)) * (rows.length - 1)), r = rows[Math.min(Math.max(i, 0), rows.length - 1)], px = x(Math.min(Math.max(i, 0), rows.length - 1));
  pen.lineWidth = 1; pen.strokeStyle = '#5c5c63'; pen.beginPath(); pen.moveTo(px, 4); pen.lineTo(px, ht - 4); pen.stroke();
  shown.forEach((n, k) => { const p = r.find((q) => q[0] === n); if (!p) return; pen.fillStyle = '#161618'; pen.beginPath(); pen.arc(px, y(p[1]), 6, 0, 7); pen.fill(); pen.fillStyle = HUES[k]; pen.beginPath(); pen.arc(px, y(p[1]), 4, 0, 7); pen.fill(); });
  tip.replaceChildren(...r.filter(([n]) => shown.includes(n)).map(([n, v]) => h('div', {}, h('span', {}, n), h('b', {}, String(v))))); tip.hidden = false;
  tip.style.left = Math.min(px + 24, w - tip.offsetWidth) + 'px'; tip.style.top = '46px';
}
addEventListener('resize', () => { if (tab === 'monitor' && plotting) plot(); });

// MARK: Nemeka used a tool: the page shows it at once.

onTool(({ tool }) => { if (tool === 'page') return; if (['flash', 'read', 'send', 'reset'].includes(tool) && tab !== 'monitor' && tab !== 'debugger') { tab = 'monitor'; } rev = ''; pulse(); });
document.addEventListener('visibilitychange', () => pulse());
pulse();
