// Video Editor: the hand and Nemeka work on the same film. The film lives in the program; the page draws it and plays it.
import { call, onTool, onProgress, pick, reveal, save, showing } from '/nemeka/kit.js';
import { Player } from './player.js';

const $ = (id) => document.getElementById(id), root = document.documentElement;
/** An element: h('b.on', { title: '…' }, children…). What a person wrote is only ever text. */
const h = (what, props = {}, ...inside) => {
  const [tag, ...names] = what.split('.'), el = Object.assign(document.createElement(tag || 'div'), props);
  if (names.length) el.className = names.join(' ');
  el.append(...inside.flat().filter((x) => x !== null && x !== undefined && x !== false)); return el;
};
const clock = (s, tenth = true) => { const t = Math.round(Math.max(0, s) * 10) / 10, m = Math.floor(t / 60); return `${m}:${tenth ? (t % 60).toFixed(1).padStart(4, '0') : String(Math.floor(t % 60)).padStart(2, '0')}`; };
const limit = (v, a, b) => Math.min(Math.max(v, a), b), db = (v) => v <= -60 ? 'Off' : `${v > 0 ? '+' : ''}${Math.round(v)} dB`;
const short = (s) => s < 60 ? 'now' : s < 3600 ? `${Math.round(s / 60)} min` : s < 86400 ? `${Math.round(s / 3600)} h` : `${Math.round(s / 86400)} d`;
const looks = { 'bold-outline': 'Bold outline', 'cinematic-serif': 'Cinematic', 'keyword-sticker': 'Sticker', 'place-card': 'Place card', 'hook-title': 'Hook title', 'chapter-card': 'Chapter' };

let film = null, films = [], chosen = null, scale = 20, players = [], compare = false, from = null, snap = true, follow = true, strips = {}, drag = null, waiting = 0;
const main = () => players[0], shot = (id = chosen) => film?.shots.find((s) => s.id === id);
const now = () => main()?.at ?? 0;

// MARK: What it says

let quiet;
function tell(text, how = '') { clearTimeout(quiet); $('told').textContent = text; $('told').className = how; $('told').hidden = !text; if (text && how !== 'busy') quiet = setTimeout(() => { $('told').hidden = true; }, how === 'bad' ? 7000 : 3500); }
onProgress((text) => tell(text, 'busy'));

// MARK: The film

function take(r, { ai = false } = {}) {
  const before = film; film = r.film; films = r.films;
  if (before?.id !== film?.id) { chosen = null; if (!film || !before?.versions.some((v) => v.id === film.id)) compare = false; }
  if (!shot()) chosen = null;
  if (compare && !(film?.versions.length > 1)) compare = false;
  const none = !film || !film.shots.length;
  $('empty').hidden = !none; if (none) return empty();
  stage(); head(); side(); line();
  if (ai) for (const s of film.shots) { const old = before?.shots.find((x) => x.id === s.id); if (!old || old.start !== s.start || old.length !== s.length || old.text !== s.text) $('lanes').querySelector(`[data-id="${CSS.escape(s.id)}"]`)?.classList.add('new'); }
  said();
}

/** Everything the hand does goes through here: done by the program, drawn when it is done. */
async function act(what, args = {}, busy) {
  if (busy) tell(busy, 'busy'); waiting++;
  try { take(await call('hand', { do: what, ripple: follow, ...args })); if (busy) tell(''); return true; } catch (e) { tell(e.message, 'bad'); side(); line(); return false; } finally { waiting--; }
}

let saidTimer;
function said() {
  clearTimeout(saidTimer);
  saidTimer = setTimeout(() => {
    if (!film) return;
    const s = shot();
    showing(`The film “${film.name}”${film.letter ? `, version ${film.letter}` : ''} is on the page (${clock(film.length)}), the line is at ${clock(now())}.`
      + (s ? ` Selected: ${s.n ? 'shot ' + s.n : s.ref}${s.text ? ` “${s.text}”` : ''} (“this shot”, “this one”).` : '')
      + (film.notes.length ? ` The user just changed by hand: ${film.notes.join('; ')}. Start from the film as it is now.` : ''));
  }, 400);
}

function stage() {
  const want = compare ? film.versions : [film];
  if (players.length !== want.length || players.some((p, i) => p.root.dataset.id !== want[i].id && compare)) { players.forEach((p) => p.close()); players = []; $('stage').replaceChildren(); }
  want.forEach((v, i) => {
    let p = players[i];
    if (!p) {
      const screen = h('div.screen'); $('stage').append(screen);
      if (compare) screen.append(foot(v));
      p = players[i] = new Player(screen, { muted: compare && v.id !== (from ?? film.id) });
      if (compare) screen.prepend(p.box);
      p.trouble = (t) => tell(t, 'bad');
      if (!i) { p.tick = ticked; p.ended = () => { players.forEach((q) => q.pause()); played(); }; }
      p.box.onclick = () => toggle();
    } else if (compare) p.root.querySelector('footer').replaceWith(foot(v));
    p.root.dataset.id = v.id;
    p.show(compare ? { every: film.every, ...v } : film);
  });
}
/** A film without a picture shows what is being said. */
function words() {
  if (!film.soundOnly || compare) return;
  const t = now(), s = film.shots.find((x) => x.text !== undefined && t >= x.start && t < x.start + x.length), who = s && film.voices.find((v) => v.id === s.speaker), box = players[0].box, key = s ? s.id + s.text + who?.name + who?.color : 'none';
  let p = box.querySelector('p'); if (!p) box.append(p = h('p')); if (p.key === key) return; p.key = key;
  p.replaceChildren(...(s ? [who ? h('small', { textContent: who.name, style: `color:${who.color}` }) : null, s.text] : [h('span.quiet', { textContent: film.shots.some((x) => x.text !== undefined) ? '' : film.name })]).filter(Boolean));
}
function foot(v) {
  return h('footer', {}, h('b', { textContent: v.letter }), h('span.quiet', { textContent: v.note ? `${v.note}, ${clock(v.length)}` : clock(v.length) }),
    h('button', { textContent: v.kept ? 'Kept' : 'Keep', disabled: v.kept, className: v.kept ? '' : 'main', onclick: () => act('keep', { id: v.id }) }),
    h('button.plain', { textContent: (from ?? film.id) === v.id ? 'You hear this one' : 'Hear this one', disabled: (from ?? film.id) === v.id, onclick: () => { from = v.id; film.versions.forEach((x, i) => players[i]?.mute(x.id !== v.id)); stage(); } }));
}

function head() {
  $('name').firstElementChild.textContent = film.name;
  const v = $('versions'); v.hidden = film.versions.length < 2;
  v.replaceChildren(...film.versions.map((x) => h('button', { textContent: x.letter, className: !compare && x.id === film.id ? 'on' : '', title: x.note ?? '', onclick: async () => { compare = false; take(await call('choose_film', { id: x.id })); } })),
    h('button', { textContent: 'Compare', className: compare ? 'on' : '', onclick: () => { compare = !compare; from = film.id; players.forEach((p) => p.pause()); played(); stage(); head(); } }));
  $('undo-it').disabled = !film.steps.length; $('redo-it').disabled = !film.redo;
  $('undo-it').title = film.steps[0] ? `Undo: ${film.steps[0].text} (⌘Z)` : 'Undo'; $('long').textContent = '/ ' + clock(film.length);
  $('do-words').hidden = !film.media.some((m) => m.sound);
  $('do-quiet').hidden = $('do-words').hidden;
}

function empty() {
  players.forEach((p) => p.close()); players = []; $('stage').replaceChildren(); showing('No film is open on the page.');
  const list = films.filter((f) => f.length).slice(0, 5);
  $('empty').replaceChildren(h('h1', { textContent: 'Start with a video' }), h('p.quiet', { textContent: 'Choose your files, or ask Nemeka: “cut the silences out of this video and add subtitles”.' }),
    h('button.main', { textContent: 'Choose files', onclick: add }),
    list.length ? h('div.list', {}, list.map((f) => h('button', { onclick: () => choose(f.id) }, h('span', { textContent: f.name }), h('em', { textContent: clock(f.length, false) })))) : null);
}
const choose = async (id) => { try { take(await call('choose_film', { id })); } catch (e) { tell(e.message, 'bad'); } };

const kinds = ['mov', 'mp4', 'm4v', 'png', 'jpg', 'jpeg', 'heic', 'gif', 'webp', 'mp3', 'm4a', 'wav', 'aif', 'aiff', 'aac', 'flac'];
async function add() {
  try {
    const files = await pick(kinds, true); if (!files.length) return;
    tell(files.length > 1 ? `Adding ${files.length} files…` : 'Adding…', 'busy'); take(await call('bring', { paths: files.map((f) => f.path) })); tell('');
  } catch (e) { tell(e.message, 'bad'); }
}
async function make() {
  $('export').disabled = true; tell('Exporting…', 'busy');
  try {
    const r = await call('make'); take(await call('state'));
    if (r.here) tell(`${r.name} is in the folder of this conversation.`); else { const s = await save(r.path, r.name); tell(s.saved ? `${s.name} is saved.` : ''); }
  } catch (e) { tell(e.message, 'bad'); } finally { $('export').disabled = false; }
}

// MARK: Playing

function ticked() { const t = now(); words(); $('at').textContent = clock(t); place(); if (compare) for (const p of players.slice(1)) if (p.on && !p.video.paused && Math.abs(p.at - t) > .12 && t < p.film.length) p.seek(t); }
function played() { const on = !!main()?.on; $('play-it').querySelector('use').setAttribute('href', on ? '#pause' : '#play'); $('play-it').ariaLabel = on ? 'Pause' : 'Play'; }
function toggle(speed = 1) { const on = !main().on; players.forEach((p) => { p.speed = speed; on ? p.play() : p.pause(); }); played(); if (!on) said(); }
function go(t) { players.forEach((p) => p.seek(t)); ticked(); said(); }
function shuttle(way) {
  if (!main().on) { if (way < 0) return go(now() - 1); return toggle(1); }
  const speed = limit(way > 0 ? main().speed * 2 : main().speed / 2, .5, 4); players.forEach((p) => { p.speed = speed; p.video.playbackRate = speed; }); tell(speed === 1 ? '' : `${speed}×`);
}
function place() {
  const x = now() * scale; $('line').style.transform = `translateX(${x}px)`;
  const r = $('roll'); if (main()?.on && (x > r.scrollLeft + r.clientWidth - 30 || x < r.scrollLeft)) r.scrollLeft = x - 40;
}

// MARK: The timeline

const order = ['v2', 'v1', 't1', 'a1', 'a2', 'a3'], tall = (t) => t.id === 'v1';
function line() {
  const room = $('roll').clientWidth - 8, fit = room / Math.max(1, film.length); scale = fit * Math.pow(Math.max(1, 90 / fit), $('zoom').value / 100); $('zoom').style.setProperty('--v', $('zoom').value + '%');
  const tracks = order.map((id) => film.tracks.find((t) => t.id === id)).filter(Boolean), width = Math.max(room, film.length * scale);
  $('names').replaceChildren(...tracks.map((t) => h(`div.nm${tall(t) ? '.p' : ''}${t.muted ? '.off' : ''}`, {}, t.sound ? h('button', { textContent: t.name, title: t.muted ? 'Turn its sound on' : 'Turn its sound off (⌥: hear it alone)', onclick: (e) => e.altKey ? act('solo', { id: t.id }) : act('mute', { id: t.id, on: !t.muted }) }) : t.name)));
  const step = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600].find((s) => s * scale > 58) ?? 1200, rule = h('div.rule');
  for (let t = 0; t < film.length; t += step) if (film.length < step || t * scale < width - 26) rule.append(h('span', { textContent: clock(t, false), style: `left:${t * scale}px` }));
  for (const m of film.markers) rule.append(h('b', { title: `${m.text}, ${clock(m.at)}`, style: `left:${m.at * scale}px` }));
  for (const c of film.checks) if (c.at !== null && c.state !== 'passed') rule.append(h('b.y', { title: c.text, style: `left:${c.at * scale}px` }));
  rule.onpointerdown = (e) => { rule.setPointerCapture(e.pointerId); const at = (e) => go(limit((e.clientX - rule.getBoundingClientRect().left) / scale, 0, film.length)); at(e); rule.onpointermove = at; rule.onpointerup = () => { rule.onpointermove = null; }; };
  $('lanes').style.width = width + 'px';
  $('lanes').replaceChildren(rule, ...tracks.map((t) => h(`div.lane${tall(t) ? '.p' : ''}${t.muted && t.kind === 'audio' ? '.off' : ''}`, { onpointerdown: (e) => { if (e.target === e.currentTarget) choosing(null); } }, film.shots.filter((s) => s.track === t.id).map(clip))), h('div', { id: 'line' }));
  $('at').textContent = clock(now()); place(); words(); for (const s of film.shots) ink(s);
}
function clip(s) {
  const gone = film.media.find((m) => m.id === s.media)?.gone, voice = film.voices.find((v) => v.id === s.speaker);
  const el = h(`div.clip.${s.kind === 'text' ? 'text' : s.kind}.${s.track}${s.id === chosen ? '.sel' : ''}${gone ? '.gone' : ''}`, { title: gone ? `${s.name} is not on this Mac any more` : s.text ?? `${s.name}, ${clock(s.start)} to ${clock(s.start + s.length)}` },
    s.kind === 'text' ? [voice ? h('i', { style: `background:${voice.color}` }) : null, s.text] : [h('canvas'), s.n && s.length * scale > 9 + 7 * String(s.n).length ? h('b', { textContent: s.n }) : null, mark(s) ? h('u', { textContent: mark(s) }) : null], h('s'), h('s'));
  el.dataset.id = s.id; el.style.left = s.start * scale + 'px'; el.style.width = Math.max(4, s.length * scale - 2) + 'px';
  el.onpointerdown = (e) => hold(e, s, el); return el;
}
const mark = (s) => [s.speed !== 1 ? s.speed + '×' : '', s.reversed ? '◀' : '', s.frozen ? '❄︎' : ''].filter(Boolean).join(' ');

/** The pictures of a shot and the shape of its sound. */
async function ink(s) {
  if (!s.media) return;
  const canvas = $('lanes').querySelector(`[data-id="${CSS.escape(s.id)}"] canvas`); if (!canvas) return;
  const strip = await (strips[s.media + film.id] ??= load(s.media)); if (!canvas.isConnected || !strip) return;
  const dots = devicePixelRatio || 1, w = canvas.clientWidth, high = canvas.clientHeight, W = canvas.width = Math.min(8000, Math.round(w * dots)), H = canvas.height = high * dots, pen = canvas.getContext('2d'), k = W / w;
  const source = (x) => s.from + x / w * s.length * (s.frozen ? 0 : s.speed);
  if (s.kind === 'video' && strip.img) {
    const one = strip.img.width / strip.count, wide = high * one / strip.img.height;
    for (let x = 0; x < w; x += wide) { const i = limit(Math.floor(source(x + wide / 2) / strip.every), 0, strip.count - 1); pen.drawImage(strip.img, i * one, 0, one, strip.img.height, x * k, 0, wide * k + 1, H); }
  }
  if (s.kind === 'audio' && strip.shape) {
    pen.fillStyle = { a2: '#67b6d6', a3: '#a48be0', a1: '#7cc79a' }[s.track] ?? '#67b6d6'; const gain = Math.pow(10, s.db / 40);
    for (let x = 1; x < w; x += 3.5) { let top = 0; for (let j = Math.floor(source(x) * 20), to = Math.max(j + 1, Math.floor(source(x + 3.5) * 20)); j < to; j++) top = Math.max(top, (strip.shape.charCodeAt(j) - 48) / 60 || 0); const t = Math.max(1.5, limit((top - .35) / .65 * gain, 0, 1) * (high - 8)); pen.fillRect(x * k, (high - t) / 2 * k, 2 * k, t * k); }
  }
}
async function load(media) {
  try {
    const r = await call('strip', { film: film.id, media }); if (r.pictures) { r.img = new Image(); r.img.src = '/data/' + r.pictures; await r.img.decode(); } return r;
  } catch { return null; }
}

/** Take a clip: its middle moves it, its edges trim it. */
function hold(e, s, el) {
  if (e.button) return; e.stopPropagation(); choosing(s.id, el);
  const edge = e.target.tagName === 'S' ? (e.target === el.querySelector('s') ? 'start' : 'end') : null, x0 = e.clientX, end = s.start + s.length;
  const sticks = [now(), 0, ...film.shots.filter((x) => x.id !== s.id && x.track !== s.track || !order.slice(0, 2).includes(s.track)).filter((x) => x.id !== s.id).flatMap((x) => [x.start, x.start + x.length])];
  const stick = (t) => { if (!snap) return t; const near = sticks.reduce((a, b) => Math.abs(b - t) < Math.abs(a - t) ? b : a, Infinity); return Math.abs(near - t) * scale < 7 ? near : t; };
  drag = null; el.setPointerCapture(e.pointerId);
  el.onpointermove = (m) => {
    const d = (m.clientX - x0) / scale; if (!drag && Math.abs(m.clientX - x0) < 3) return; drag ??= {}; el.classList.add('drag');
    if (edge === 'start') { drag.at = limit(stick(s.start + d), 0, end - .04); el.style.left = drag.at * scale + 'px'; el.style.width = (end - drag.at) * scale - 2 + 'px'; } else if (edge) { drag.at = Math.max(s.start + .04, stick(end + d)); el.style.width = (drag.at - s.start) * scale - 2 + 'px'; } else if (s.track === 'v1') {
      el.style.left = (s.start + d) * scale + 'px';
      const middle = s.start + d + s.length / 2, others = film.shots.filter((x) => x.track === 'v1' && x.id !== s.id), next = others.find((x) => x.start + x.length / 2 > middle);
      drag.before = next?.id ?? ''; const x = next ? next.start : Math.max(...others.map((o) => o.start + o.length), 0);
      let line = $('drop') ?? h('div', { id: 'drop' }); line.style.left = x * scale - 1 + 'px'; const lane = el.parentElement; line.style.top = lane.offsetTop + 'px'; $('lanes').append(line);
    } else { let at = stick(s.start + d); if (at === s.start + d) at = stick(end + d) - s.length; drag.at = Math.max(0, at); el.style.left = drag.at * scale + 'px'; }
    if (edge) tell(`${clock(edge === 'start' ? end - drag.at : drag.at - s.start)} long`);
  };
  el.onpointerup = el.onpointercancel = (u) => {
    el.onpointermove = el.onpointerup = el.onpointercancel = null; el.classList.remove('drag'); $('drop')?.remove(); const did = drag; drag = null;
    if (!did) return; if (u.type === 'pointercancel') return line();
    if (edge) act('edge', { id: s.id, text: edge, at: did.at }); else if (s.track === 'v1') { const list = film.shots.filter((x) => x.track === 'v1').sort((a, b) => a.start - b.start), i = list.findIndex((x) => x.id === s.id); (list[i + 1]?.id ?? '') === did.before ? line() : act('reorder', { id: s.id, ...(did.before ? { before: did.before } : {}) }); } else act('move', { id: s.id, at: did.at });
  };
}
function choosing(id) { if (chosen === id) return; chosen = id; for (const el of $('lanes').querySelectorAll('.clip')) el.classList.toggle('sel', el.dataset.id === id); side(); said(); }

// MARK: On the side

const seg = (list, on, does) => h('div.seg', { role: 'group' }, list.map(([v, t]) => h('button', { textContent: t, className: v === on ? 'on' : '', onclick: () => does(v) })));
const list = (values, on, does, label) => { const el = h('select', { onchange: () => does(el.value), ariaLabel: label }, values.map(([v, t]) => h('option', { value: v, textContent: t, selected: String(v) === String(on) }))); return el; };
const slide = (value, does, label) => {
  const out = h('output', { textContent: db(value) }), el = h('input', { type: 'range', min: -40, max: 12, step: 1, value: limit(value, -40, 12), ariaLabel: label });
  const paint = () => el.style.setProperty('--v', (el.value - -40) / 52 * 100 + '%'); paint();
  const v = () => +el.value <= -40 ? -60 : +el.value; el.oninput = () => { paint(); out.textContent = db(v()); }; el.onchange = () => does(v()); el.ondblclick = () => { el.value = 0; el.oninput(); does(0); }; return [el, out];
};
const near = (values, v, unit) => (values.includes(v) ? values : [...values, v].sort((a, b) => a - b)).map((x) => [x, unit(x)]);

function side() {
  if ($('side').contains(document.activeElement) && ['TEXTAREA', 'INPUT'].includes(document.activeElement.tagName) && document.activeElement.type !== 'range' && document.activeElement.dataset.held === '1') return;
  const keep = $('side').scrollTop; $('side').replaceChildren(...[inspector(), sound(), voices(), checks(), changes()].filter(Boolean)); $('side').scrollTop = keep;
}
const typing = (el, does) => { el.onfocus = () => { el.dataset.held = '1'; }; el.onblur = () => { el.dataset.held = ''; does(el.value); }; el.onkeydown = (e) => { e.stopPropagation(); if (e.key === 'Escape') { el.value = el.defaultValue; el.blur(); } if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); el.blur(); } }; return el; };

function inspector() {
  const s = shot(); if (!s) return h('section', {}, h('p.quiet', { style: 'margin:0', textContent: 'Click a shot or a subtitle to change it, or tell Nemeka “shorten shot 3”.' }));
  const does = (what, more = {}) => act(what, { id: s.id, ...more });
  if (s.text !== undefined) {
    const people = film.voices;
    return h('section', {}, h('h2', {}, 'Subtitle ' + s.ref.split(' ').pop(), h('small', { textContent: `${clock(s.start)} to ${clock(s.start + s.length)}` })), h('div.f', {},
      h('div.wide', {}, typing(h('textarea', { value: s.text, defaultValue: s.text, ariaLabel: 'Words' }), (v) => { if (v.trim() && v.trim() !== s.text) does('words', { text: v }); })),
      'Place', seg([['top', 'Top'], ['middle', 'Middle'], ['bottom', 'Bottom']], s.place ?? 'bottom', (v) => does('place', { text: v })),
      'Size', seg([['S', 'S'], ['M', 'M'], ['L', 'L']], s.size ?? 'M', (v) => does('size', { text: v })),
      'Look', list(film.styles.map((x) => [x, looks[x] ?? x]), s.style ?? 'bold-outline', (v) => does('style', { text: v }), 'Look'),
      people.length ? ['Said by', list([...(s.speaker ? [] : [['', 'Nobody yet']]), ...people.map((p) => [p.id, p.name]), ['new', 'Someone else']], s.speaker ?? '', (v) => v && does('speaker', { text: v }), 'Said by')] : null),
    people.length ? null : h('div.acts', {}, h('button', { textContent: 'Find who speaks', onclick: () => act('speakers', {}, 'Listening to who speaks…') })));
  }
  const media = film.media.find((m) => m.id === s.media), picture = s.kind === 'video', fades = [0, .2, .3, .5, 1, 2, 3], off = (v) => v ? `${v} s` : 'None';
  return h('section', {}, h('h2', {}, s.n ? `${film.soundOnly ? 'Section' : 'Shot'} ${s.n}` : s.ref[0].toUpperCase() + s.ref.slice(1), h('small', { textContent: s.name, style: 'overflow:hidden;text-overflow:ellipsis;white-space:nowrap' })), h('div.f', {},
    'Length', typing(h('input', { value: s.length.toFixed(1) + ' s', defaultValue: s.length.toFixed(1) + ' s', ariaLabel: 'Length in seconds' }), (v) => { const n = parseFloat(v.replace(',', '.')); if (n > 0 && Math.abs(n - s.length) > .04) does('edge', { text: 'end', at: s.start + n }); }),
    media?.kind === 'image' ? null : ['Speed', list(near([.25, .5, .75, 1, 1.25, 1.5, 2, 4], s.speed, (x) => x + '×'), s.speed, (v) => does('speed', { value: +v }), 'Speed')],
    'Fade in', list(near(fades, +s.fadeIn.toFixed(2), off), +s.fadeIn.toFixed(2), (v) => does('fadeIn', { value: +v }), 'Fade in'),
    'Fade out', list(near(fades, +s.fadeOut.toFixed(2), off), +s.fadeOut.toFixed(2), (v) => does('fadeOut', { value: +v }), 'Fade out')),
  media?.sound && !s.linked ? h('div.f.s3', { style: 'margin-top:9px' }, 'Volume', slide(s.db, (v) => does('volume', { value: v }), 'Volume')) : null,
  h('div.acts', {}, h('button', { textContent: 'Duplicate', onclick: () => does('duplicate') }),
    picture && media?.kind === 'video' ? h('button', { textContent: 'Backwards', className: s.reversed ? 'on' : '', onclick: () => act('reverse', { id: s.id }, 'Turning the shot around…') }) : null,
    picture && media?.kind === 'video' && !s.reversed ? h('button', { textContent: 'Hold the picture', title: 'The picture under the line stays for the whole shot', className: s.frozen ? 'on' : '', onclick: () => does('freeze', { at: limit(now(), s.start, s.start + s.length - .04) }) }) : null,
    picture && media?.sound && !s.linked ? h('button', { textContent: 'Sound apart', title: 'Its sound becomes its own piece', onclick: () => does('detach') }) : null,
    h('button', { textContent: 'Replace', onclick: async () => { try { const f = await pick(kinds); if (f.length) does('replace', { text: f[0].path }); } catch (e) { tell(e.message, 'bad'); } } })));
}
function sound() {
  const tracks = film.tracks.filter((t) => t.sound); if (!tracks.length) return null;
  const music = tracks.find((t) => t.id === 'a3'), names = { v1: 'Pictures', a1: 'Sound', a2: 'Voice', a3: 'Music' };
  return h('section', {}, h('h2', {}, 'Sound', film.sound?.lufs != null && !film.sound.old ? h('small', { textContent: `${Math.round(film.sound.lufs)} LUFS`, title: 'Loudness, as measured. -14 to -16 suits most sites.' }) : null),
    h('div.f.s3', {}, tracks.flatMap((t) => { const [el, out] = slide(t.db, (v) => act('trackVolume', { id: t.id, value: v }), `Volume of ${names[t.id]}`); if (t.muted) { el.className = 'off'; out.textContent = 'Off'; } return [h('button.n', { textContent: names[t.id] ?? t.name, title: 'Click: on or off. ⌥ click: hear it alone', onclick: (e) => e.altKey ? act('solo', { id: t.id }) : act('mute', { id: t.id, on: !t.muted }) }), el, out]; })),
    h('div.acts', {}, music && tracks.length > 1 ? h('button', { textContent: 'Lower the music under the voice', className: music.duck ? 'on' : '', onclick: () => act('duck', { on: !music.duck }) }) : null,
      h('button', { textContent: 'Even level', title: 'Bring the whole sound to the usual level for a video (-16 LUFS)', onclick: () => act('level', {}, 'Measuring the sound…') })));
}
function voices() {
  if (!film.speakers.length) return null; const o = film.options;
  return h('section', {}, h('h2', {}, 'Voices', h('button.link', { hidden: film.speakers.length < 2, textContent: 'Merge', style: 'margin-left:auto;background:none;height:18px;padding:0;color:var(--color-text-info);font-size:12px', onclick: (e) => menu(e.currentTarget, film.speakers.flatMap((a) => film.speakers.filter((b) => b.id !== a.id).map((b) => ({ text: `${a.name} is ${b.name}`, does: () => act('voiceMerge', { id: a.id, text: b.id }) })))) })),
    film.speakers.map((v) => h('div.who', {}, h('button.dot', { style: `background:${v.color}`, ariaLabel: `Colour of ${v.name}`, onclick: (e) => menu(e.currentTarget, film.palette.map((c) => ({ dot: c, text: { '#4DB8FF': 'Blue', '#FF9F5A': 'Orange', '#7EE081': 'Green', '#C9A0FF': 'Purple' }[c] ?? c, on: c === v.color, does: () => act('voiceColor', { id: v.id, text: c }) }))) }),
      typing(h('input', { value: v.name, defaultValue: v.name, ariaLabel: 'Name of the voice' }), (t) => { if (t.trim() && t.trim() !== v.name) act('voiceName', { id: v.id, text: t.trim() }); }),
      h('button.plain.small', { title: 'Hear this voice', ariaLabel: `Hear ${v.name}`, style: 'height:22px;padding:0 4px', onclick: () => { const s = film.shots.find((x) => x.speaker === v.id); if (s) { go(s.start); if (!main().on) toggle(); } } }, h('em', { textContent: `${v.lines} line${v.lines > 1 ? 's' : ''}` })))),
    h('div', { style: 'margin-top:8px' }, [['color', 'Colour the subtitles'], ['names', 'Show the names'], ['srt', 'Names in the .srt file']].map(([k, t]) => h('label.c', {}, h('input', { type: 'checkbox', checked: o[k], onchange: (e) => act('options', { [k]: e.target.checked }) }), t))));
}
function checks() {
  if (!film.checks.length) return null;
  return h('section', {}, h('h2', { textContent: 'Checked by Nemeka' }), film.checks.map((c) => h('div.st', { title: c.text, onclick: () => c.at !== null && go(c.at) }, h(`i.${c.state === 'passed' ? 'g' : 'y'}`), h('span', { textContent: c.text }), h('em', { textContent: c.at !== null ? clock(c.at) : '' }))));
}
function changes() {
  if (!film.steps.length) return null;
  return h('section', {}, h('h2', { textContent: 'Changes' }), film.steps.slice(0, 12).map((s, i) => h('div.st', { title: (s.you ? 'You: ' : 'Nemeka: ') + s.text }, h(s.you ? 'i.y' : 'i'), h('span', { textContent: s.text }), h('span', {}, h('button', { textContent: 'Undo', title: i ? `Undo this and the ${i} after it` : 'Undo this', onclick: () => act('undo', { steps: i + 1 }) }), h('em', { textContent: short(s.ago) })))));
}

// MARK: Menus

function menu(by, items) {
  const m = $('menu'); if (m.by === by && !m.hidden) return shut();
  m.replaceChildren(...items.map((i) => i === '-' ? h('hr') : i.head ? h('h3', { textContent: i.head }) : i.el ?? h('button', { role: 'menuitem', disabled: i.off, className: i.on ? 'on' : '', onclick: () => { shut(); i.does(); } }, i.dot ? h('i', { style: `width:11px;height:11px;border-radius:6px;background:${i.dot}` }) : null, h('span', { textContent: i.text }), i.note ? h('em', { textContent: i.note }) : null)));
  m.hidden = false; m.by = by; const r = by.getBoundingClientRect(); m.style.left = limit(r.left, 8, innerWidth - m.offsetWidth - 8) + 'px'; m.style.top = limit(r.bottom + 6, 8, innerHeight - m.offsetHeight - 8) + 'px'; m.querySelector('button')?.focus({ preventScroll: true });
}
const shut = () => { $('menu').hidden = true; $('menu').by = null; };
addEventListener('pointerdown', (e) => { if (!$('menu').contains(e.target) && !$('menu').by?.contains(e.target)) shut(); }, true);
$('name').onclick = () => {
  const row = (f) => ({ text: f.name, note: clock(f.length, false), on: f.id === film.id, does: () => choose(f.id) }), here = films.filter((f) => f.here || f.id === film.id), other = films.filter((f) => !here.includes(f) && f.length);
  menu($('name'), [...here.map(row), ...(other.length ? [{ head: 'From other conversations' }, ...other.slice(0, 20).map(row)] : []), '-', { text: 'Rename', does: rename }, { text: 'Make another version', does: () => act('version') }, { text: 'Remove this film', does: async () => { try { take(await call('remove_film', { id: film.id })); tell('Removed. Your videos are still where they were.'); } catch (e) { tell(e.message, 'bad'); } } }]);
};
function rename() { const el = typing(h('input', { value: film.name, defaultValue: film.name, ariaLabel: 'Name of the film' }), (v) => { shut(); if (v.trim() && v.trim() !== film.name) act('rename', { text: v.trim() }); }); menu($('name'), [{ el }]); el.select(); }

// MARK: Buttons and keys

const under = () => { const s = shot(), t = now(), at = (x) => t > x.start + .02 && t < x.start + x.length - .02; return s && at(s) ? s : film.shots.find((x) => x.n && at(x)) ?? film.shots.find((x) => x.kind === 'audio' && at(x)); };
const does = {
  cut: () => { const s = under(); s ? act('split', { id: s.id, at: now() }) : tell('Put the line inside a shot first.'); },
  out: () => chosen ? act('delete', { id: chosen }) : tell('Click what you want to take out first.'),
  undo: () => film.steps.length && act('undo'), redo: () => film.redo && act('redo'),
};
$('undo-it').onclick = does.undo; $('redo-it').onclick = does.redo; $('add').onclick = add; $('export').onclick = make; $('play-it').onclick = () => toggle();
$('do-cut').onclick = does.cut; $('do-out').onclick = does.out; $('do-quiet').onclick = () => act('silences', {}, 'Listening for silences…');
$('do-words').onclick = () => { const go = () => act('subtitles', {}, 'Listening to the film…'); film.shots.some((s) => s.text !== undefined) ? menu($('do-words'), [{ text: 'Write them again from the voice', does: go }, { text: 'Add one here', does: () => act('caption', { text: 'New subtitle', at: now() }) }]) : go(); };
const flag = (el, on) => { el.classList.toggle('on', on); el.ariaPressed = on; };
$('snap-it').onclick = () => { snap = !snap; flag($('snap-it'), snap); }; $('follow-it').onclick = () => { follow = !follow; flag($('follow-it'), follow); }; flag($('snap-it'), true); flag($('follow-it'), true);
const zoomed = () => { const r = $('roll'), x = now() * scale - r.scrollLeft; line(); r.scrollLeft = now() * scale - x; }; $('zoom').oninput = zoomed;
$('roll').addEventListener('wheel', (e) => { if (!e.ctrlKey && !e.metaKey) return; e.preventDefault(); $('zoom').value = +$('zoom').value - e.deltaY * .4; zoomed(); }, { passive: false });
new ResizeObserver(() => film?.shots.length && line()).observe($('roll'));
addEventListener('keydown', (e) => {
  if (e.key === 'Escape') { if (!$('menu').hidden) return shut(); return choosing(null); }
  if (!film?.shots.length || ['INPUT', 'TEXTAREA', 'SELECT'].includes(e.target.tagName) && e.target.type !== 'range' && e.target.type !== 'checkbox') return;
  const k = e.key.toLowerCase(), s = shot(), one = 1 / film.fps, cmd = e.metaKey || e.ctrlKey;
  const f = cmd ? { z: () => e.shiftKey ? does.redo() : does.undo(), d: () => s && act('duplicate', { id: s.id }) }[k] : {
    ' ': () => toggle(), k: () => main().on && toggle(), l: () => shuttle(1), j: () => shuttle(-1), s: does.cut, backspace: does.out, delete: does.out, m: () => act('marker', { at: now() }), d: () => s && act('duplicate', { id: s.id }),
    arrowleft: () => go(now() - (e.shiftKey ? 1 : one)), arrowright: () => go(now() + (e.shiftKey ? 1 : one)), home: () => go(0), end: () => go(film.length),
    i: () => s && act('edge', { id: s.id, text: 'start', at: now() }), o: () => s && act('edge', { id: s.id, text: 'end', at: now() }), f: async () => { if (!s) return; const v = s.fadeIn || s.fadeOut ? 0 : .3; await act('fadeIn', { id: s.id, value: v }) && act('fadeOut', { id: s.id, value: v }); },
    '+': () => { $('zoom').value = +$('zoom').value + 12; zoomed(); }, '=': () => { $('zoom').value = +$('zoom').value + 12; zoomed(); }, '-': () => { $('zoom').value -= 12; zoomed(); },
  }[k];
  if (f) { e.preventDefault(); e.target.closest?.('button')?.blur(); f(); }
});

onTool(async ({ tool, failed }) => { if (['look_at_film', 'show_film'].includes(tool) && failed) return; tell(''); try { take(await call('state'), { ai: true }); } catch {} });
take(await call('state').catch((e) => { tell(e.message, 'bad'); return { film: null, films: [] }; }));
