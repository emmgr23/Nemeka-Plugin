// Cut: the hand and Nemeka work on the same film. The film lives in the program; the page draws it.
import { call, onTool, showing, pick, save } from '/nemeka/kit.js';

const $ = (id) => document.getElementById(id);
const scroll = $('scroll'), track = $('track'), canvas = $('canvas'), pen = canvas.getContext('2d');
const players = [$('v0'), $('v1')];
const TOP = 22, PICTURES = 54, SOUND = 34, SIDE = 14;
let film = { film: '', length: 0, pieces: [], videos: {} }, strips = {}, chosen = null, now = 0, playing = false, on = 0, scale = 40, zoom = 0, drag = null, busy = false;

const clock = (s) => `${Math.floor(s / 60)}:${(s % 60).toFixed(1).padStart(4, '0')}`;
const address = (video) => '/data/files/' + encodeURIComponent(video);
const x = (time) => SIDE + time * scale;
const limit = (v, a, b) => Math.min(Math.max(v, a), b);
const pieceAt = (time) => film.pieces.find((p) => time < p.to - 1e-6) ?? film.pieces.at(-1);
const same = (a, b) => a.video === b.video && Math.abs(a.start - b.start) < .01 && Math.abs(a.end - b.end) < .01 && a.volume === b.volume;

// MARK: The film

function take(f, { ai = false } = {}) {
  const before = film;
  film = f;
  if (before.film !== f.film) { chosen = null; now = 0; fillFilms(); }
  chosen = f.pieces.some((p) => p.number === chosen) ? chosen : null;
  now = limit(now, 0, Math.max(0, f.length - .02));
  for (const v of Object.keys(f.videos)) if (!strips[v]) loadStrip(v);
  layout();
  if (ai) for (const el of $('pieces').children) {
    const p = f.pieces[el.dataset.i];
    if (!before.pieces.some((b) => same(b, p))) { el.classList.add('new'); setTimeout(() => el.classList.remove('new'), 1600); }
  }
  if (f.did) say(f.did, ai);
  if (!playing) still();
  tell();
}

let quietly;
function say(text, ai = false) {
  $('did').textContent = text; $('did').className = 'on' + (ai ? ' ai' : '');
  clearTimeout(quietly); quietly = setTimeout(() => $('did').classList.remove('on'), ai ? 6000 : 3000);
}

async function act(tool, args = {}) {
  if (busy) return;
  busy = true;
  try { take(await call(tool, args)); } catch (e) { say(e.message.replace(/^Error executing tool \w+: /, '')); }
  busy = false;
}

async function loadStrip(name) {
  strips[name] = { waiting: true };
  try {
    const s = await call('strip', { name }), picture = new Image();
    picture.src = '/data/' + s.picture.split('/').map(encodeURIComponent).join('/');
    await picture.decode();
    strips[name] = { ...s, picture };
  } catch { delete strips[name].waiting; }
  draw();
}

// What Nemeka knows of the page: “this one” means something.
let telling;
function tell() {
  clearTimeout(telling);
  telling = setTimeout(() => {
    if (!film.pieces.length) return showing('No video is open yet. The person opens one with the button.');
    const p = pieceAt(now);
    showing(`The film “${film.film}”: ${film.length.toFixed(1)} s, ${film.pieces.length} piece(s). The line is at ${now.toFixed(1)} s, on piece ${p.number}.` + (chosen ? ` Piece ${chosen} is selected.` : ''));
  }, 350);
}

// MARK: Playing. Two players: the next piece is ready in the other one, so the cut is not heard.

function ready(player, p, inside) {
  const src = address(p.video);
  if (player.dataset.src !== src) { player.dataset.src = src; player.src = src; }
  if (Math.abs(player.currentTime - inside) > .02) player.currentTime = inside;
  player.volume = Math.min(1, p.volume);
}

function still() {
  const p = pieceAt(now);
  players.forEach((v, i) => v.classList.toggle('on', i === on && !!p));
  if (p) ready(players[on], p, limit(p.start + now - p.from, p.start, p.end - .02));
  head();
}

function play() {
  if (!film.pieces.length) return;
  if (now >= film.length - .05) now = 0;
  playing = true;
  still();
  players[on].play().catch(() => stop());
  prepare();
  buttons();
  requestAnimationFrame(tick);
}

function prepare() {
  const next = film.pieces[pieceAt(now).number];
  if (next) { const other = players[1 - on]; other.pause(); ready(other, next, next.start); }
}

function stop() {
  playing = false;
  players.forEach((v) => v.pause());
  buttons(); head(); tell();
}

function tick() {
  if (!playing) return;
  const p = pieceAt(now), v = players[on];
  now = limit(p.from + v.currentTime - p.start, p.from, p.to);
  if (v.currentTime >= p.end - .012 || v.ended) {
    const next = film.pieces[p.number];
    if (!next) { now = film.length; return stop(); }
    now = next.from;
    v.pause(); on = 1 - on;
    still();
    players[on].play().catch(() => stop());
    prepare();
  }
  head(true);
  requestAnimationFrame(tick);
}

const go = (time) => { const was = playing; if (was) stop(); now = limit(time, 0, Math.max(0, film.length - .02)); still(); tell(); if (was) play(); };

// MARK: Drawing

function layout() {
  const room = scroll.clientWidth - 2 * SIDE, fit = film.length ? room / film.length : 40;
  scale = fit * Math.pow(Math.max(1, 160 / fit), zoom / 100);
  track.style.width = `${Math.max(scroll.clientWidth, film.length * scale + 2 * SIDE)}px`;
  $('pieces').replaceChildren(...film.pieces.map((p, i) => {
    const el = document.createElement('div');
    el.className = 'piece' + (p.number === chosen ? ' on' : '');
    el.dataset.i = i; el.role = 'option'; el.tabIndex = -1; el.ariaSelected = p.number === chosen;
    el.ariaLabel = `Piece ${p.number}, ${p.video}, ${clock(p.from)} to ${clock(p.to)}`;
    el.style.left = `${x(p.from) + 1}px`; el.style.width = `${Math.max(3, (p.to - p.from) * scale - 2)}px`;
    if ((p.to - p.from) * scale > 26) for (const side of ['l', 'r']) { const e = document.createElement('i'); e.className = 'edge ' + side; el.append(e); }
    return el;
  }));
  $('empty').hidden = film.pieces.length > 0;
  $('total').textContent = film.length ? '/ ' + clock(film.length) : '';
  buttons(); draw(); head();
}

function draw() {
  const w = scroll.clientWidth, h = 116, dots = devicePixelRatio || 1, left = scroll.scrollLeft;
  if (canvas.width !== Math.round(w * dots)) { canvas.width = Math.round(w * dots); canvas.height = h * dots; canvas.style.width = w + 'px'; }
  pen.setTransform(dots, 0, 0, dots, 0, 0);
  pen.clearRect(0, 0, w, h);
  // The ruler: one number about every ninety points.
  const step = [.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600].find((s) => s * scale > 78) ?? 1200;
  pen.font = '10.5px -apple-system, system-ui, sans-serif'; pen.fillStyle = 'rgba(255,255,255,.45)';
  if (film.length) for (let t = Math.max(0, Math.floor((left - SIDE) / scale / step) * step); x(t) - left < w && t <= film.length; t += step)
    pen.fillText(step < 1 ? clock(t) : clock(t).slice(0, -2), x(t) - left + 1, 13);
  for (const p of film.pieces) {
    const a = x(p.from) - left + 1, long = Math.max(3, (p.to - p.from) * scale - 2);
    if (a > w || a + long < 0) continue;
    pen.save();
    pen.beginPath(); pen.roundRect(a, TOP, long, PICTURES + SOUND, 7); pen.clip();
    pen.fillStyle = '#2b2b30'; pen.fillRect(a, TOP, long, PICTURES + SOUND);
    const s = strips[p.video];
    if (s?.picture) {
      // The small picture of each place, so the timeline reads like a film.
      for (let c = Math.max(0, Math.floor(-a / s.width)) * s.width; c < long && a + c < w; c += s.width) {
        const n = limit(Math.floor((p.start + (c + s.width / 2) / scale) / s.every), 0, s.count - 1);
        pen.drawImage(s.picture, (n % s.columns) * s.width, Math.floor(n / s.columns) * s.height, s.width, s.height, a + c, TOP, s.width, PICTURES);
      }
      const total = film.videos[p.video].length, middle = TOP + PICTURES + SOUND / 2, high = Math.min(1.25, p.volume);
      pen.fillStyle = p.volume ? 'rgba(140,227,166,.62)' : 'rgba(255,255,255,.16)';
      if (s.sound.length) for (let c = Math.max(0, Math.floor(-a / 3)) * 3; c < long && a + c < w; c += 3) {
        const v = s.sound[Math.floor((p.start + c / scale) / total * s.sound.length)] ?? 0, tall = Math.max(1.5, v / 100 * (SOUND - 8) * (high || .5));
        pen.fillRect(a + c, middle - tall / 2, 1.8, tall);
      }
    }
    pen.restore();
  }
}

function head(follow = false) {
  $('head').style.transform = `translateX(${x(now) - .75}px)`;
  $('head').hidden = !film.pieces.length;
  $('clock').textContent = clock(now);
  if (follow && x(now) - scroll.scrollLeft > scroll.clientWidth - 60) scroll.scrollLeft = x(now) - 80;
}

function buttons() {
  const some = film.pieces.length > 0;
  $('toggle').innerHTML = `<svg><use href="#i-${playing ? 'pause' : 'play'}"/></svg>`;
  $('toggle').ariaLabel = playing ? 'Pause' : 'Play';
  for (const id of ['toggle', 'split', 'silences', 'zoom']) $(id).disabled = !some;
  $('remove').disabled = $('volume').disabled = !chosen;
  $('undo').disabled = !film.undo; $('redo').disabled = !film.redo;
  $('volume').value = chosen ? film.pieces[chosen - 1].volume * 100 : 100;
  if (!making) $('export').disabled = !some;
}

function choose(n) {
  chosen = n;
  for (const el of $('pieces').children) { const mine = +el.dataset.i + 1 === n; el.classList.toggle('on', mine); el.ariaSelected = mine; }
  buttons(); tell();
}

// MARK: The hand

scroll.onpointerdown = (e) => {
  if (e.button || !film.pieces.length) return;
  const time = (e.clientX - scroll.getBoundingClientRect().left + scroll.scrollLeft - SIDE) / scale;
  const el = e.target.closest('.piece'), edge = e.target.closest('.edge');
  if (e.offsetY > 116 && e.target === scroll) return; // the scroll bar
  scroll.setPointerCapture(e.pointerId);
  const p = el && film.pieces[el.dataset.i];
  if (edge) { choose(p.number); drag = { kind: edge.classList.contains('l') ? 'start' : 'end', p, el, from: e.clientX }; return; }
  if (p) choose(p.number); else choose(null);
  drag = { kind: p ? 'piece' : 'line', p, el, from: e.clientX };
  go(time);
};

scroll.onpointermove = (e) => {
  if (!drag) return;
  const moved = e.clientX - drag.from, time = (e.clientX - scroll.getBoundingClientRect().left + scroll.scrollLeft - SIDE) / scale;
  if (drag.kind === 'line') return go(time);
  if (drag.kind === 'piece') {
    if (!drag.far && Math.abs(moved) < 7) return;
    if (film.pieces.length < 2) { drag.kind = 'line'; return; }
    drag.far = true;
    drag.el.classList.add('held');
    drag.el.style.transform = `translateX(${moved}px)`;
    const others = film.pieces.filter((q) => q !== drag.p), middle = (drag.p.from + drag.p.to) / 2 + moved / scale;
    let to = 1; for (const q of others) if (middle > (q.from + q.to) / 2) to++;
    drag.to = to;
    const after = others[to - 2];
    $('mark').hidden = false;
    $('mark').style.left = `${(after ? x(after.to) : x(others[0].from)) - 1.5}px`;
    return;
  }
  const v = film.videos[drag.p.video], by = moved / scale;
  const at = drag.kind === 'start' ? limit(drag.p.start + by, 0, drag.p.end - .1) : limit(drag.p.end + by, drag.p.start + .1, v.length);
  drag.value = at;
  const start = drag.kind === 'start' ? at : drag.p.start, end = drag.kind === 'end' ? at : drag.p.end;
  drag.el.style.width = `${(end - start) * scale - 2}px`;
  if (drag.kind === 'start') drag.el.style.left = `${x(drag.p.from) + 1 + (start - drag.p.start) * scale}px`;
  // The picture of the edge being pulled.
  players.forEach((q, i) => q.classList.toggle('on', i === on));
  ready(players[on], drag.p, limit(at, 0, v.length - .05));
};

scroll.onpointerup = scroll.onpointercancel = (e) => {
  const d = drag; drag = null;
  $('mark').hidden = true;
  if (!d) return;
  if (d.kind === 'piece' && d.far) {
    d.el.classList.remove('held'); d.el.style.transform = '';
    if (e.type === 'pointerup' && d.to !== d.p.number) { chosen = d.to; act('move', { piece: d.p.number, to: d.to }); }
  } else if ((d.kind === 'start' || d.kind === 'end') && d.value !== undefined) {
    act('trim', { piece: d.p.number, [d.kind]: +d.value.toFixed(3) }).then(layout);
  }
};

scroll.onscroll = draw;
scroll.addEventListener('wheel', (e) => { if (!e.ctrlKey && !e.metaKey) return; e.preventDefault(); setZoom(zoom - e.deltaY * .5); }, { passive: false });
new ResizeObserver(layout).observe(scroll);

function setZoom(z) {
  const place = x(now) - scroll.scrollLeft;
  zoom = limit(z, 0, 100); $('zoom').value = zoom;
  layout();
  scroll.scrollLeft = x(now) - place;
  draw();
}

const remove = () => chosen && act('remove', { piece: chosen });
const split = () => act('split', { time: +now.toFixed(3) });
$('toggle').onclick = () => playing ? stop() : play();
$('split').onclick = split; $('remove').onclick = remove;
$('undo').onclick = () => act('undo'); $('redo').onclick = () => act('redo');
$('zoom').oninput = () => setZoom(+$('zoom').value);
$('volume').onchange = () => act('volume', { piece: chosen, level: $('volume').value / 100 });
$('silences').onclick = async () => { say('Listening…'); await act('cut_silences'); };

addEventListener('keydown', (e) => {
  if (e.target.matches('input:not([type=range]), select')) return;
  const command = e.metaKey || e.ctrlKey, key = e.key.toLowerCase();
  const does = command && key === 'z' ? () => act(e.shiftKey ? 'redo' : 'undo')
    : command ? null : { ' ': () => playing ? stop() : play(), s: split, backspace: remove, delete: remove, arrowleft: () => go(now - (e.shiftKey ? 1 : 1 / 30)), arrowright: () => go(now + (e.shiftKey ? 1 : 1 / 30)) }[key];
  if (!does) return;
  e.preventDefault(); does();
});

// MARK: Open, and give back

async function add() {
  const files = await pick(['mp4', 'mov', 'm4v', 'webm', 'mkv'], true).catch((e) => { say(e.message); return []; });
  for (const f of files) { say(`Reading ${f.name}…`); await act('add_video', { path: f.path }); }
}
$('add').onclick = $('first').onclick = add;

let making = false;
$('export').onclick = async () => {
  making = true; $('export').disabled = true; $('export').textContent = '0 %';
  const timer = setInterval(async () => { const p = await call('progress').catch(() => null); if (making && p && !p.done && p.percent !== undefined) $('export').textContent = `${p.percent} %`; }, 700);
  try {
    let r = await call('export', { name: film.film, here: false });
    while (!r.done) { await new Promise((ok) => setTimeout(ok, 800)); r = await call('progress'); }
    clearInterval(timer);
    const kept = await save(r.file, r.file.split('/').pop());
    say(kept.saved ? `Saved as ${kept.name}` : 'Not saved. Export again when you want.');
  } catch (e) { say(e.message); }
  clearInterval(timer);
  making = false; $('export').textContent = 'Export'; buttons();
};

async function fillFilms() {
  const names = await call('films').catch(() => []);
  const options = [...(names.includes(film.film) || !film.film ? names : [film.film, ...names])].map((n) => new Option(n, n));
  options.push(new Option('New film', ''));
  if (!film.film) options.at(-1).selected = true;
  $('films').replaceChildren(...options);
  $('films').value = film.film;
}
$('films').onchange = () => { stop(); act('open_film', { name: $('films').value }); };

// MARK: Nemeka used a tool

onTool(async ({ tool, failed }) => {
  if (failed || ['film', 'look', 'progress', 'strip', 'films'].includes(tool)) return;
  const was = playing; if (was) stop();
  const did = { split: 'Nemeka cut the film', cut_out: 'Nemeka took a passage out', remove: 'Nemeka took a piece out', move: 'Nemeka moved a piece', trim: 'Nemeka trimmed a piece',
    cut_silences: 'Nemeka took the silences out', volume: 'Nemeka changed the sound', undo: 'Nemeka undid the last change', redo: 'Nemeka did it again', export: 'The film is ready', open_video: 'Nemeka opened a video' }[tool];
  take({ ...await call('film'), did }, { ai: true });
});

take({ ...await call('film'), did: '' });
fillFilms();
