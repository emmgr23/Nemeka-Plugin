// Song Splitter: the switches and the volumes play the song as it will be saved.
import { call, onTool, onProgress, showing, pick, save } from '/nemeka/kit.js';

const $ = (id) => document.getElementById(id);
const COLOURS = ['#64b0f4', '#f2a659', '#70cf7d', '#c299f8', '#f4859e', '#66d1d1'];
const ICONS = { play: '<svg viewBox="0 0 17 17"><path d="M5.500 3v11l8.500-5.500z"/></svg>', pause: '<svg viewBox="0 0 17 17"><path d="M4.500 3.500h3v10h-3zM9.500 3.500h3v10h-3z"/></svg>' };
const PIECE = 4;
let song = null, score = null, alone = null, before = null, notesOnly = false, busy = false;

const clock = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
const address = (file) => '/data/songs/' + [song.id, ...file.split('/')].map(encodeURIComponent).join('/');
const limit = (v, a, b) => Math.min(Math.max(v, a), b);

// MARK: Playing. The tracks are read piece by piece and start on the same clock: they never drift, and a long song stays light.

const player = {
  audio: null, tracks: {}, on: false, at: 0, began: 0, turn: 0, next: 0, playing: new Set(),
  get time() { return this.on ? limit(this.at + Math.max(0, this.audio.currentTime - this.began), 0, song.seconds) : this.at; },

  async open(files) {
    this.stop(); this.tracks = {};
    this.audio ??= new AudioContext({ sampleRate: 44100 });
    for (const [name, url] of Object.entries(files)) {
      const head = await (await fetch(url, { headers: { Range: 'bytes=0-4095' } })).arrayBuffer(), v = new DataView(head);
      let i = 12, rate = 44100, channels = 2, data = 44, size = 0;
      while (i + 8 < head.byteLength) {
        const id = String.fromCharCode(...new Uint8Array(head, i, 4)), n = v.getUint32(i + 4, true);
        if (id === 'fmt ') { channels = v.getUint16(i + 10, true); rate = v.getUint32(i + 12, true); }
        if (id === 'data') { data = i + 8; size = n; break; }
        i += 8 + n + (n % 2);
      }
      const gain = this.audio.createGain(); gain.connect(this.audio.destination);
      this.tracks[name] = { url, rate, channels, data, size, gain };
    }
    this.volumes();
  },
  volumes() { for (const [name, t] of Object.entries(this.tracks)) t.gain.gain.setTargetAtTime(heard(name), this.audio.currentTime, .015); },

  async piece(t, from) {
    const frame = t.channels * 2, first = Math.floor(from * t.rate), a = t.data + first * frame;
    const b = Math.min(a + PIECE * t.rate * frame, t.data + t.size) - 1;
    if (a > b) return null;
    const raw = new Int16Array(await (await fetch(t.url, { headers: { Range: `bytes=${a}-${b}` } })).arrayBuffer());
    const long = Math.floor(raw.length / t.channels), buffer = this.audio.createBuffer(t.channels, Math.max(1, long), t.rate);
    for (let c = 0; c < t.channels; c++) { const out = buffer.getChannelData(c); for (let i = 0; i < long; i++) out[i] = raw[i * t.channels + c] / 32768; }
    return buffer;
  },
  async feed(turn) {
    const all = Object.values(this.tracks), from = this.next;
    if (from >= song.seconds) return;
    this.next += PIECE;
    const buffers = await Promise.all(all.map((t) => this.piece(t, from)));
    if (turn !== this.turn) return;
    if (!this.began) this.began = this.audio.currentTime + .08;
    const when = this.began + from - this.at;
    all.forEach((t, i) => {
      if (!buffers[i]) return;
      const s = this.audio.createBufferSource(); s.buffer = buffers[i]; s.connect(t.gain);
      // Late (the Mac was busy): what is missed is skipped, so the tracks stay together.
      const late = Math.max(0, this.audio.currentTime - when);
      if (late < buffers[i].duration) s.start(when + late, late);
      this.playing.add(s); s.onended = () => this.playing.delete(s);
    });
  },
  async start(at = this.at) {
    this.stop();
    await this.audio.resume();
    this.at = at >= song.seconds - .1 ? 0 : at; this.began = 0; this.next = this.at; this.on = true; draw();
    const turn = ++this.turn;
    await this.feed(turn);
    while (turn === this.turn) {
      if (this.time >= song.seconds) { this.stop(); this.at = 0; draw(); return; }
      if (this.next - this.time < PIECE * 1.6) await this.feed(turn);
      await new Promise((ok) => setTimeout(ok, 250));
    }
  },
  stop() { this.at = this.on ? this.time : this.at; this.on = false; this.turn++; for (const s of this.playing) try { s.stop(); } catch {} this.playing.clear(); },
};

const heard = (name) => { const l = song.lanes.find((x) => x.name === name); return l ? (l.on ? l.volume : 0) : 1; };
const files = () => Object.fromEntries(song.lanes.map((l) => [l.name, address(l.file)]));

async function toggle(notes) {
  if (busy) return;
  const same = notes === notesOnly && Object.keys(player.tracks).length;
  if (player.on && same) { player.stop(); return draw(); }
  busy = true;
  try {
    if (!same) {
      const at = player.time;
      if (notes) { $('hear').textContent = 'Getting ready'; const r = await call('hear_notes'); await player.open(Object.fromEntries(Object.entries(r.files).map(([k, f]) => [k, address(f)]))); } else await player.open(files());
      player.at = at; notesOnly = notes;
    }
    player.start(); draw();
  } catch (e) { say(e.message); } finally { busy = false; draw(); }
}
const seek = (share) => { player.on ? player.start(share * song.seconds) : (player.at = share * song.seconds); draw(); };

// MARK: Drawing

function take(s) {
  const other = s?.id !== song?.id;
  if (other) { player.stop(); player.at = 0; player.tracks = {}; score = null; alone = null; notesOnly = false; }
  song = s;
  $('song').hidden = !s;
  if (!s) return;
  $('facts').textContent = [clock(s.seconds), s.bpm && `${s.steady ? '' : 'about '}${s.bpm} BPM`, s.key].filter(Boolean).join(', ');
  $('midi').hidden = $('savemidi').hidden = !s.midi;
  if (other || $('lanes').children.length !== s.lanes.length) build();
  for (const [i, l] of s.lanes.entries()) paint($('lanes').children[i], l);
  if (other && s.midi) call('notes', { song: s.id }).then((n) => { if (song?.id === s.id) { score = n; roll(); } });
  if (player.audio) player.volumes();
  roll(); draw();
}

function build() {
  $('lanes').replaceChildren(...song.lanes.map((l) => {
    const el = document.createElement('div'); el.className = 'lane';
    el.innerHTML = `<input type="checkbox" class="switch" role="switch"><b></b><div class="wave"><canvas></canvas><div><canvas></canvas></div></div><button class="only">Only this</button><input type="range" min="0" max="100">`;
    const [on, name, wave, only, volume] = el.children;
    name.textContent = l.shown; on.ariaLabel = l.shown; volume.ariaLabel = `Volume of ${l.shown}`;
    const mine = () => song.lanes.find((x) => x.name === l.name);
    on.onchange = () => { alone = null; mine().on = on.checked; changed(); };
    volume.oninput = () => { mine().volume = volume.value / 100; changed(); };
    volume.ondblclick = () => { mine().volume = 1; changed(); };
    only.onclick = () => {
      if (alone === l.name) { for (const x of song.lanes) x.on = before[x.name]; alone = null; } else {
        if (!alone) before = Object.fromEntries(song.lanes.map((x) => [x.name, x.on]));
        for (const x of song.lanes) x.on = x.name === l.name; alone = l.name;
      }
      changed();
    };
    wave.onclick = (e) => seek((e.clientX - wave.getBoundingClientRect().left) / wave.clientWidth);
    return el;
  }));
}

function paint(el, l) {
  const [on, , wave, only, volume] = el.children;
  el.classList.toggle('off', !l.on); on.checked = l.on; volume.value = l.volume * 100; volume.disabled = !l.on; volume.style.setProperty('--v', l.volume * 100 + '%');
  only.classList.toggle('on', alone === l.name); only.textContent = alone === l.name ? 'All again' : 'Only this'; only.hidden = song.lanes.length < 2;
  const dots = devicePixelRatio || 1, w = wave.clientWidth, h = 34;
  for (const [c, colour] of [[wave.children[0], '#6c6c73'], [wave.children[1].children[0], '#64b0f4']]) {
    c.width = w * dots; c.height = h * dots;
    const pen = c.getContext('2d'), bars = Math.max(20, Math.min(120, Math.floor(w / 4))), step = w / bars;
    pen.scale(dots, dots); pen.fillStyle = colour;
    for (let i = 0; i < bars; i++) {
      let top = 0; for (let k = Math.floor(i * l.shape.length / bars); k < Math.max(Math.floor(i * l.shape.length / bars) + 1, (i + 1) * l.shape.length / bars); k++) top = Math.max(top, (l.shape.charCodeAt(k) - 48) / 60 || 0);
      const tall = Math.max(1.8, Math.pow(top, .8) * h * l.volume ** .5);
      pen.beginPath(); pen.roundRect(i * step, (h - tall) / 2, step * .58, tall, step * .29); pen.fill();
    }
  }
}

// How loud a part of the MIDI is: like the track where it is heard.
const partHeard = (name) => { const own = ['Bass', 'Drums'].includes(name) && song.lanes.find((l) => l.name === name); const l = own || song.lanes.find((x) => ['Everything else', 'Instrumental'].includes(x.name)) || song.lanes[0]; return l.on && l.volume > 0; };

function roll() {
  if (!song?.midi || !score) { $('parts').replaceChildren(); return; }
  const c = $('notes'), dots = devicePixelRatio || 1, w = c.clientWidth, h = c.clientHeight, pen = c.getContext('2d');
  c.width = w * dots; c.height = h * dots; pen.scale(dots, dots);
  const own = score.tracks.filter((t) => !t.drums).flatMap((t) => t.notes.map((n) => n[2])), drums = score.tracks.some((t) => t.drums), floor = drums ? h - 20 : h;
  const low = Math.min(...own, 48) - 1, high = Math.max(...own, low + 12) + 1, row = limit(floor / (high - low), 1.6, 6);
  // The song may end a little after its last note: the line follows the seconds of the song.
  const beats = Math.max(score.length, song.seconds * (song.bpm || 120) / 60), bars = beats / 4, every = [1, 2, 4, 8, 16, 32, 64].find((n) => bars / n <= 9) ?? 128;
  pen.fillStyle = '#222226'; for (let k = every; k < bars; k += every) pen.fillRect(k * 4 / beats * w, -10, 1, h + 20);
  let on = 0;
  $('parts').replaceChildren(...score.tracks.map((t, i) => {
    const live = partHeard(t.name), colour = COLOURS[i % COLOURS.length]; on += live;
    pen.fillStyle = colour;
    for (const [a, n, p, v] of t.notes) {
      pen.globalAlpha = (.45 + .5 * v / 127) * (live ? 1 : .18);
      if (t.drums) pen.fillRect(a / beats * w, floor + 5 + ({ 36: 10, 38: 5 }[p] ?? 0), 1.6, 3); else pen.fillRect(a / beats * w, (high - p) / (high - low) * (floor - row), Math.max(1.4, n / beats * w - .5), row);
    }
    pen.globalAlpha = 1;
    const s = document.createElement('span'), dot = document.createElement('i'); dot.style.background = colour; s.append(dot, t.name); s.className = live ? '' : 'off';
    return s;
  }));
  $('count').textContent = `${on} instrument${on === 1 ? '' : 's'}`; $('savemidi').disabled = !on;
}

let drawing = false;
function draw() {
  if (!song) return;
  const t = player.time, share = song.seconds ? t / song.seconds : 0;
  $('play').innerHTML = player.on && !notesOnly ? ICONS.pause : ICONS.play; $('play').ariaLabel = player.on && !notesOnly ? 'Pause' : 'Play';
  if ($('hear').textContent !== 'Getting ready' || !busy) $('hear').textContent = player.on && notesOnly ? 'Stop the notes' : 'Hear the notes';
  $('label').textContent = song.label; $('save').disabled = song.silent;
  const move = () => {
    const at = player.time, part = song.seconds ? at / song.seconds : 0;
    $('clock').textContent = `${clock(at)} / ${clock(song.seconds)}`;
    for (const el of $('lanes').children) el.querySelector('.wave div').style.clipPath = `inset(0 ${100 - part * 100}% 0 0)`;
    $('line').style.transform = `translateX(${part * $('roll').clientWidth}px)`;
  };
  move();
  if (player.on && !drawing) { drawing = true; const tick = () => { if (!player.on) { drawing = false; return; } move(); requestAnimationFrame(tick); }; requestAnimationFrame(tick); }
  tell();
}

let telling, sending;
function changed() {
  for (const [i, l] of song.lanes.entries()) paint($('lanes').children[i], l);
  if (player.audio) player.volumes();
  roll();
  clearTimeout(sending);
  sending = setTimeout(async () => {
    const id = song.id, r = await call('set_mix', { off: song.lanes.filter((l) => !l.on).map((l) => l.name), volume: Object.fromEntries(song.lanes.map((l) => [l.name, l.volume])) });
    if (song?.id === id) { Object.assign(song, r); draw(); }
  }, 120);
}
function tell() {
  clearTimeout(telling);
  telling = setTimeout(() => showing(song ? `The song “${song.song}”. What is heard: ${song.label}. The line is at ${clock(player.time)}.` : 'No song is open yet.'), 400);
}

let quiet;
const say = (text) => { $('did').textContent = text; clearTimeout(quiet); quiet = setTimeout(() => $('did').textContent = 'What you hear is what is saved', 6000); };

async function give(midi) {
  try { const f = await call('save_mix', { midi }), kept = await save(f.file, f.name); say(kept.saved ? `Saved as ${kept.name}` : 'Not saved'); } catch (e) { say(e.message); }
}
$('save').onclick = () => give(false); $('savemidi').onclick = () => give(true);
$('play').onclick = () => toggle(false); $('hear').onclick = () => toggle(true);
$('roll').onclick = (e) => seek((e.clientX - $('roll').getBoundingClientRect().left) / $('roll').clientWidth);
addEventListener('keydown', (e) => {
  if (!song || e.metaKey || e.target.matches('select, input[type=range]')) return;
  if (e.key === ' ') { e.preventDefault(); toggle(notesOnly); }
  if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') { e.preventDefault(); seek(limit(player.time + (e.key === 'ArrowLeft' ? -5 : 5), 0, song.seconds) / song.seconds); }
});
new ResizeObserver(() => { if (song) { for (const [i, l] of song.lanes.entries()) paint($('lanes').children[i], l); roll(); draw(); } }).observe($('song'));

// MARK: Opening, and the work

async function add() {
  const [f] = await pick(['mp3', 'm4a', 'wav', 'flac', 'aif', 'aiff', 'mp4', 'mov']).catch((e) => { say(e.message); return []; });
  if (!f) return;
  watch();
  try { await call('open_song', { path: f.path }); } catch (e) { trouble = e.message; }
  refresh();
}
$('open').onclick = $('first').onclick = add;
$('stop').onclick = () => call('stop');

let trouble = '', watching;
function working(w) {
  const now = !!w?.song;
  $('work').hidden = !now; $('open').disabled = now;
  if (now) {
    player.stop(); $('song').hidden = $('empty').hidden = true;
    $('working').textContent = `Working on ${w.song}`;
    const at = w.steps.findIndex((s) => s.id === w.step);
    $('steps').replaceChildren(...w.steps.map((s, i) => { const li = document.createElement('li'); li.textContent = s.text; li.className = i < at ? 'done' : i === at ? 'now' : ''; if (i === at && w.part > .01) { const p = document.createElement('span'); p.textContent = `${Math.round(w.part * 100)} %`; li.append(p); } return li; }));
  }
  return now;
}
function watch() {
  clearInterval(watching);
  watching = setInterval(async () => { const w = await call('progress').catch(() => null); if (!working(w)) { clearInterval(watching); refresh(); } }, 1000);
}

async function refresh() {
  const s = await call('state');
  $('songs').hidden = !s.songs.length;
  $('songs').replaceChildren(...s.songs.map((n) => new Option(n, n))); if (s.song) $('songs').value = s.song.id;
  if (working(s.work)) { watch(); return; }
  take(s.song); $('empty').hidden = !!s.song; $('trouble').textContent = trouble;
  if (trouble && s.song) say(trouble);
  trouble = '';
}
$('songs').onchange = async () => take(await call('choose', { song: $('songs').value }));

// Nemeka used a tool, or a long one says where it is.
onTool(() => refresh());
onProgress(() => { if ($('work').hidden) watch(); });
refresh();
