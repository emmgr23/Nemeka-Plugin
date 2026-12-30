// MaixCAM: the hand and Nemeka use the same camera. What it knows lives in the program; the page draws it.
import { call, onTool, showing, say, reveal } from '/nemeka/kit.js';

const $ = (q) => document.querySelector(q);
const main = $('main'), menu = $('#menu');
let state = { cameras: [], projects: [], apps: [] }, live = {}, rev = '', since = 0, shot = 0, picture = null, lines = [], of = [null, null];
let tab = recall('tab') ?? 'screen', saidID = null, opened = null, code = null, asking = false, soon = 0, was = '', follow = true;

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
  const s = (Date.now() - ms) / 1000, f = new Intl.RelativeTimeFormat('en', { numeric: 'auto' });
  for (const [unit, n] of [['year', 31536000], ['month', 2592000], ['week', 604800], ['day', 86400], ['hour', 3600], ['minute', 60]]) if (s >= n) return f.format(-Math.floor(s / n), unit);
  return 'just now';
};
const camera = () => state.cameras.find((c) => c.host === live.camera);

// MARK: Talking with the program

async function ask(what, args = {}) {
  const r = await call('page', { ...(what ? { do: what } : {}), ...args, seen: rev, since, shot, camera: of[0] ?? '', program: of[1] ?? '', looks: tab === 'screen' && document.visibilityState === 'visible' });
  take(r);
  return r.answer;
}

function take(r) {
  const before = live, changed = r.rev !== rev;
  live = r.live;
  if (r.state) state = r.state;
  rev = r.rev;
  const now = [live.camera ?? null, live.program ?? null];
  if (now[0] !== of[0] || now[1] !== of[1]) { lines = []; since = 0; if (live.shot === undefined) { picture = null; shot = 0; } of = now; }
  if (live.fresh) lines = [];
  if (live.lines?.length) { lines.push(...live.lines); if (lines.length > 400) lines.splice(0, lines.length - 400); }
  since = live.next ?? 0;
  if (live.picture) { picture = 'data:image/jpeg;base64,' + live.picture; shot = live.shot; }
  head();
  const same = ['phase', 'program', 'end', 'busy', 'done', 'problem', 'step', 'title'].every((k) => before[k] === live[k]);
  if (changed || !same || tab !== was) draw();
  else if (tab === 'screen') more();
  tell();
}

async function pulse() {
  clearTimeout(soon);
  if (!asking && document.visibilityState === 'visible') {
    asking = true;
    try { await ask(); if ($('#said').dataset.lost) quiet(); } catch (e) { note(e.message, true); $('#said').dataset.lost = '1'; }
    asking = false;
  }
  // While a program runs, the next picture is asked for as soon as this one is drawn: a slow Mac shows fewer, never late ones.
  soon = setTimeout(pulse, document.visibilityState !== 'visible' ? 1500 : tab === 'screen' && live.phase === 'running' ? 60 : live.busy || !['idle', 'ready', undefined].includes(live.phase) ? 300 : 1200);
}
const go = (what, args) => ask(what, args).then((a) => { pulse(); return a; }).catch((e) => note(e.message, true));

// What Nemeka knows of the page: “this program” means something.
function tell() {
  const c = camera();
  showing(`Tab: ${tab}. Camera: ${c ? c.name + (c.on ? '' : ', off') : 'none'}.${live.program ? ` Program: ${live.program}, ${live.phase === 'running' ? 'running' : 'stopped'}.` : ''}${tab === 'projects' && opened ? ` Project open: ${opened}.` : ''}`).catch(() => {});
}
function note(text, bad = false) { const s = $('#said'); s.hidden = false; s.className = bad ? 'bad' : ''; s.firstElementChild.textContent = text; }
function quiet() { const s = $('#said'); s.hidden = true; delete s.dataset.lost; }

// MARK: The top

function head() {
  const c = camera(), w = $('#which');
  w.children[0].className = 'dot' + (c?.on ? ' on' : '');
  w.children[1].textContent = c?.name ?? 'No camera';
  w.children[2].textContent = c ? (c.on ? c.place : 'off, or away') : 'switch it on, over USB or on this Wi-Fi';
  for (const t of document.querySelectorAll('nav button')) t.setAttribute('aria-selected', t.dataset.tab === tab);
  const work = $('#work'); work.hidden = !live.busy;
  if (live.busy) work.children[1].textContent = live.step || live.busy + (live.phase === 'installing' && live.done ? `, ${live.done} %` : '…');
  if (saidID === null) saidID = live.said?.id ?? 0; else if (live.said?.id && live.said.id !== saidID) { note(live.said.text, live.said.failed); saidID = live.said.id; }
}
function pop(from, ...inside) {
  menu.replaceChildren(...inside.flat().filter(Boolean));
  menu.showPopover(); menu.style.left = menu.style.top = '0';
  const r = from.getBoundingClientRect(), m = menu.getBoundingClientRect();
  menu.style.left = Math.max(8, Math.min(r.left, innerWidth - m.width - 8)) + 'px';
  menu.style.top = (r.bottom + 4 + m.height > innerHeight - 8 ? Math.max(8, r.top - m.height - 4) : r.bottom + 4) + 'px';
}
const shut = () => menu.hidePopover();
$('#which').onclick = (e) => pop(e.currentTarget, state.cameras.length ? state.cameras.map((c) => h('button', { onclick: () => { shut(); go('choose', { host: c.host }); } }, h('i', { class: 'dot' + (c.on ? ' on' : '') }), c.name, h('small', {}, c.on ? c.place : 'away'))) : h('p', {}, 'Switch your MaixCAM on, and plug it in or put it on this Wi-Fi: it shows here by itself.'));
for (const t of document.querySelectorAll('nav button')) t.onclick = () => { tab = t.dataset.tab; keep('tab', tab); head(); draw(); pulse(); };
$('nav').onkeydown = (e) => {
  const list = [...document.querySelectorAll('nav button')], i = list.indexOf(document.activeElement), step = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
  if (step && i >= 0) { const n = list[(i + step + list.length) % list.length]; n.focus(); n.click(); }
};
$('#said button').onclick = quiet;

// MARK: The pages

function draw() {
  const down = $('.page')?.scrollTop ?? 0, same = tab === was;
  main.replaceChildren(...[pages[tab]()].flat());
  was = tab;
  if (same && $('.page')) $('.page').scrollTop = down;
  if (tab === 'screen' && follow) bottom();
}
const none = (title, text, ...more) => h('div', { class: 'none' }, icon('cam'), h('h1', {}, title), h('p', { class: 'quiet' }, text), ...more);
const bottom = () => { const o = $('.out'); if (o) o.scrollTop = o.scrollHeight; };
const line = (t) => h('div', {}, t);

const running = () => live.phase === 'running';
const wait = () => ({ connecting: 'Connecting…', asking: 'Getting ready…', installing: `Installing, ${live.done ?? 0} %`, running: picture ? null : 'Waiting for its first picture…' })[live.phase] ?? null;
const now = () => running() ? live.rate > 0 ? `${Math.round(live.rate)} images a second` : 'Running' : { stopped: 'Stopped', itself: 'Ended by itself', cut: 'Cut off', error: 'Stopped on an error' }[live.end] ?? '';

/** Only what moves: the picture, the lines, the rate. */
function more() {
  const img = $('.view img');
  if (picture && !img) return draw();
  if (img && img.src !== picture) img.src = picture;
  const n = $('.bar .now'); if (n && n.textContent !== now()) n.textContent = now();
  const out = $('.out');
  if (out && (live.fresh || live.lines?.length)) {
    out.replaceChildren(...(lines.length ? lines.map(line) : [h('div', { class: 'nothing' }, 'It has printed nothing yet.')]));
    if (follow) bottom();
  }
}

const pages = {
  screen() {
    if (!camera()) return none('No camera yet', 'Switch your MaixCAM on, and plug it in or put it on this Wi-Fi. It shows here by itself.');
    const w = wait(), bad = live.end === 'error' || live.end === 'cut', idle = !live.program;
    const view = h('div', { class: 'view' + (running() ? '' : ' past'), role: 'img', 'aria-label': picture ? 'The screen of the camera' : 'The screen of the camera, empty' },
      picture && h('img', { src: picture, alt: '' }), w ? h('div', { class: 'wait' }, h('i', { class: 'turn' }), w) : !picture && h('div', { class: 'empty' }, icon('cam'), idle ? 'What the camera shows comes here, live.' : 'This program showed nothing on the screen.'));
    view.style.aspectRatio = more.ratio ?? '';
    const img = view.querySelector('img'); if (img) img.onload = () => { const r = `${img.naturalWidth} / ${img.naturalHeight}`; if (more.ratio !== r) { more.ratio = r; view.style.aspectRatio = r; } };
    if (idle) return [view, h('div', { class: 'none' }, h('p', { class: 'quiet' }, 'Say what your camera should see or do. Nemeka writes the program, runs it and checks its screen.'), button('Say it', () => say('With my MaixCAM, ').catch((e) => note(e.message, true)), { class: 'main' }))];
    return [view,
      h('div', { class: 'bar' }, h('span', { class: 'name', title: live.program }, live.title), h('span', { class: 'now' + (bad && !running() ? ' bad' : '') }, now()), h('span', { class: 'grow' }),
        tool(state.sees ? 'eye' : 'hidden', state.sees ? 'Nemeka looks at this picture when it runs or checks a program. Click to stop it.' : 'Hidden from Nemeka. Click to let it look.', () => go('sees', { on: !state.sees }), { class: 'icon' + (state.sees ? ' seen' : '') }),
        tool('copy', 'Copy what it printed', copy, { disabled: !lines.length }),
        live.phase === 'ready' && tool('menu', 'Give the camera its own menu back now. It comes back by itself after three minutes.', () => go('leave')),
        running() ? h('button', { onclick: () => go('stop') }, icon('stop'), 'Stop') : h('button', { onclick: () => go('run', { project: live.program }), disabled: !!live.busy || !['idle', 'ready'].includes(live.phase) }, icon('play'), 'Run again')),
      live.problem && !running() && h('p', { style: 'margin:0 16px 10px;color:var(--color-text-danger)' }, live.problem),
      h('div', { class: 'out can' + (bad && !running() ? ' bad' : ''), role: 'log', tabIndex: 0, 'aria-label': 'What the program prints', onscroll: (e) => { const o = e.target; follow = o.scrollHeight - o.scrollTop - o.clientHeight < 30; } }, lines.length ? lines.map(line) : h('div', { class: 'nothing' }, running() ? 'It has printed nothing yet.' : 'It printed nothing.'))].filter(Boolean);
  },

  projects() {
    const busy = !!live.busy || !camera();
    if (!state.projects.length) return none('No program yet', 'Say what your camera should see or do. Nemeka writes the program, and it stays here.', button('Say it', () => say('With my MaixCAM, ').catch((e) => note(e.message, true)), { class: 'main' }));
    return h('div', { class: 'page' }, h('h2', {}, 'Programs'),
      h('div', { class: 'list' }, state.projects.flatMap((p) => [
        h('div', {}, p.picture ? h('img', { class: 'thumb', src: `/data/Projects/${encodeURIComponent(p.name)}/picture.jpg?${p.picture}`, alt: '' }) : h('span', { class: 'thumb' }, icon('cam')),
          h('div', { class: 'what open', role: 'button', tabIndex: 0, 'aria-expanded': opened === p.name, title: 'See its code', onclick: () => read(p.name), onkeydown: (e) => { if (e.key === 'Enter') read(p.name); } }, h('b', {}, p.title), h('small', { title: p.about }, p.about || `Changed ${ago(p.changed)}`)),
          p.installed ? h('span', { class: 'state', title: 'It is an app on the menu of the camera' }, icon('check'), 'Installed') : button('Install', () => go('install', { project: p.name }), { disabled: busy, title: 'It becomes an app on the menu of the camera and works without this Mac' }),
          live.program === p.name && running() ? tool('stop', `Stop ${p.title}`, () => go('stop')) : tool('play', `Run ${p.title}`, () => { tab = 'screen'; keep('tab', tab); go('run', { project: p.name }); }, { disabled: busy })),
        opened === p.name && h('pre', {}, code ?? '…')])),
      h('div', { class: 'foot' }, h('span', { class: 'grow' }), button('Show in Finder', () => reveal('Projects').catch(() => reveal()).catch((e) => note(e.message, true)))));
  },

  camera() {
    const c = camera(), busy = !!live.busy || !c?.on, row = (k, v) => v ? [h('dt', {}, k), h('dd', { class: 'can' }, v)] : [];
    if (!c) return none('No camera yet', 'Switch your MaixCAM on, and plug it in or put it on this Wi-Fi. It shows here by itself.');
    return h('div', { class: 'page' },
      h('dl', { class: 'facts' }, row('Model', state.model), row('System', state.system), row('Address', c.host), row('Now', c.on ? 'On, ' + c.place : 'Off, or away')),
      h('h2', {}, 'MaixPy'),
      h('div', { class: 'list' },
        h('div', {}, h('div', { class: 'what' }, h('b', {}, state.maixpy ? `MaixPy ${state.maixpy}` : 'MaixPy'), h('small', {}, !state.maixpy ? 'Its version shows after its first program' : state.newer ? `${state.newer} is out. The one you have is kept on the camera.` : state.known ? 'The latest for this camera' : 'What programs are written with')),
          state.before && button(`Go back to ${state.before}`, () => go('back'), { disabled: busy }), state.newer ? button('Update', () => go('update'), { disabled: busy, class: 'main' }) : state.known && state.maixpy && h('span', { class: 'state' }, icon('check'), 'Up to date')),
        h('div', {}, h('div', { class: 'what' }, h('b', {}, 'Its guide, for Nemeka'), h('small', {}, state.guide ? 'Read on your camera, in its own version' : 'Read on your camera at its first program')), state.guide ? h('span', { class: 'state' }, icon('check'), 'Ready') : button('Read it now', () => go('guide'), { disabled: busy }))),
      h('h2', {}, 'Installed from here'),
      state.apps.length ? h('div', { class: 'list' }, state.apps.map((a) => h('div', {}, h('div', { class: 'what' }, h('b', {}, a.title), h('small', { title: a.about }, a.about || `Version ${a.version}`)),
        h('span', { class: 'state' }, 'Starts with it'), h('button', { class: 'switch', role: 'switch', 'aria-checked': a.starts, 'aria-label': `${a.title} starts with the camera`, disabled: busy, onclick: () => go('startup', { id: a.id, on: !a.starts }) }),
        tool('bin', `Remove ${a.title} from the camera`, (e) => pop(e.currentTarget, h('p', {}, 'It leaves the menu of the camera. The program stays on this Mac.'), h('button', { class: 'danger', onclick: () => { shut(); go('uninstall', { id: a.id }); } }, 'Remove')), { disabled: busy })))) : h('p', { class: 'quiet' }, 'Nothing yet. A program that works can become an app on the menu of the camera.'));
  },
};

async function read(name) { opened = opened === name ? null : name; code = null; draw(); if (opened) { code = await ask('code', { project: name }).catch((e) => e.message); draw(); } tell(); }
function copy() {
  const t = h('textarea', { value: lines.join('\n'), style: 'position:fixed;opacity:0' });
  document.body.append(t); t.select(); document.execCommand('copy'); t.remove();
  const b = [...document.querySelectorAll('.bar .icon')].find((x) => x.title.startsWith('Copy')); b?.replaceChildren(icon('check')); setTimeout(() => b?.replaceChildren(icon('copy')), 1200);
}

// Nemeka used the camera: the page shows it at once.
onTool(({ tool }) => { if (tool === 'page') return; if (['run', 'look', 'stop'].includes(tool)) tab = 'screen'; rev = ''; pulse(); });
document.addEventListener('visibilitychange', () => pulse());
pulse();
