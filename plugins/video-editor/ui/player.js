// THE FILM, PLAYED AS IT WILL BE EXPORTED: pieces of three seconds made when they are needed, and its sound, in one player with one clock.
import { call } from '/nemeka/kit.js';

const bytes = async (path) => { const r = await fetch('/data/' + path); if (!r.ok) throw new Error('A piece of the film is missing.'); return r.arrayBuffer(); };
const PICTURE = 'video/mp4; codecs="avc1.640032"', SOUND = 'audio/mp4; codecs="mp4a.40.2"';

export class Player {
  constructor(root, { muted = false } = {}) {
    this.root = root; this.film = null; this.at = 0; this.on = false; this.muted = muted; this.speed = 1; this.tick = () => {}; this.ended = () => {}; this.trouble = () => {};
    this.box = document.createElement('div'); this.box.className = 'pic';
    this.video = document.createElement('video'); this.video.playsInline = true; this.video.disableRemotePlayback = true;
    this.still = document.createElement('img'); this.still.alt = '';
    this.box.append(this.video, this.still); root.append(this.box);
    this.video.addEventListener('seeked', () => { if (this.has(this.at)) this.still.classList.remove('on'); });
    this.watch = new ResizeObserver(() => this.fit()); this.watch.observe(root);
  }

  /** The film changed: only what is different is made again. */
  show(film) {
    const old = this.film; this.film = film;
    if (!film) return;
    this.at = Math.min(this.at, Math.max(0, film.length - .001));
    const fresh = !old || old.id !== film.id || old.width !== film.width || old.height !== film.height || !!old.pieces.length !== !!film.pieces.length || Math.abs(old.every - film.every) > 1e-6;
    this.box.classList.toggle('wave', !film.pieces.length);
    this.fit();
    if (fresh) this.open(); else {
      this.have.forEach((k, i) => { if (k && k !== film.pieces[i]) { this.have[i] = null; this.queue(this.pictures, (b) => b.remove(i * film.every, (i + 1) * film.every)); } });
      this.have.length = film.pieces.length;
      if (old.mix !== film.mix) { this.mix = null; this.queue(this.sounds, (b) => b.remove(0, Infinity)); }
      this.stretch();
    }
    this.seek(this.at); this.feed();
  }

  fit() {
    if (!this.film) return;
    const extra = [...this.root.children].reduce((n, c) => n + (c === this.box ? 0 : c.offsetHeight + 10), 0), W = this.root.clientWidth, H = this.root.clientHeight - extra;
    if (!this.film.pieces.length) { this.box.style.cssText = `height:${Math.min(180, H)}px`; return; }
    const k = Math.min(W / this.film.width, H / this.film.height);
    this.box.style.width = Math.floor(this.film.width * k) + 'px'; this.box.style.height = Math.floor(this.film.height * k) + 'px';
  }

  open() {
    this.have = []; this.mix = null; this.pictures = this.sounds = null; this.jobs = new Map(); this.busy = new Set();
    if (this.url) URL.revokeObjectURL(this.url);
    const source = this.source = new MediaSource();
    source.addEventListener('sourceopen', () => {
      if (source !== this.source) return;
      const make = (type) => { const b = source.addSourceBuffer(type); b.mode = 'sequence'; b.jobs = []; b.addEventListener('updateend', () => this.turn(b)); return b; };
      if (this.film.pieces.length) this.pictures = make(PICTURE);
      this.sounds = make(SOUND);
      this.stretch(); this.feed();
    }, { once: true });
    this.url = URL.createObjectURL(source); this.video.src = this.url; this.video.muted = this.muted;
  }

  /** One thing at a time for each half of the player. */
  queue(b, job) { if (!b) return Promise.resolve(); return new Promise((done) => { b.jobs.push([job, done]); if (!b.updating && !b.now) this.turn(b); }); }
  turn(b) {
    b.now?.(); b.now = null;
    const next = b.jobs.shift(); if (!next || this.source.readyState === 'closed') return;
    b.now = next[1];
    try { next[0](b); } catch (e) { this.lost = e; }
    if (!b.updating) queueMicrotask(() => { if (b.now === next[1]) this.turn(b); });
  }
  stretch() {
    const s = this.source, film = this.film; if (!film || s.readyState !== 'open') return;
    const last = this.pictures ?? this.sounds; if (!last) return;
    this.queue(last, () => { try { if ((this.pictures?.updating || this.sounds?.updating) !== true) s.duration = film.length; } catch {} });
  }

  has(t) { const i = Math.floor(t / this.film.every); return !this.film.pieces.length || (!!this.have[i] && this.have[i] === this.film.pieces[i]); }

  /** The pieces under the line and after it, two at a time; the far ones leave. */
  feed() {
    const film = this.film; if (!film || this.source?.readyState !== 'open') return;
    const here = Math.floor(this.at / film.every), wide = this.on ? 8 : 3;
    this.have.forEach((k, i) => { if (k && (i < here - 20 || i > here + 40)) { this.have[i] = null; this.queue(this.pictures, (b) => b.remove(i * film.every, (i + 1) * film.every)); } });
    for (let i = here; i < Math.min(film.pieces.length, here + wide) && this.busy.size < 2; i++) if (this.have[i] !== film.pieces[i] && !this.busy.has(film.pieces[i])) this.fetch(i);
    if (this.mix !== film.mix && this.mixing !== film.mix) this.listen(film.mix);
  }
  async fetch(i) {
    const film = this.film, key = film.pieces[i], source = this.source; this.busy.add(key);
    try {
      const data = await bytes((await call('piece', { film: film.id, n: i })).path);
      if (source !== this.source) return;
      if (this.film.pieces[i] === key) {
        this.lost = null;
        await this.queue(this.pictures, (b) => { b.timestampOffset = i * film.every; b.appendWindowStart = 0; b.appendWindowEnd = Infinity; b.appendBuffer(data); });
        if (this.lost) throw this.lost;
        if (this.film.pieces[i] === key) this.have[i] = key;
        if (Math.floor(this.at / film.every) === i) { this.tries = 0; this.meet(); }
      }
    } catch (e) { if (source === this.source && this.film.pieces[i] === key && (this.tries = (this.tries ?? 0) + 1) > 3) { this.trouble(e.message); return; } } finally { this.busy.delete(key); }
    this.feed();
  }
  async listen(mix) {
    this.mixing = mix; const source = this.source;
    try {
      const { path } = await call('sound', { film: this.film.id }), data = path && await bytes(path);
      if (source !== this.source || this.film.mix !== mix) return;
      this.silent = !data;
      if (data) { await this.queue(this.sounds, (b) => b.remove(0, Infinity)); await this.queue(this.sounds, (b) => { b.timestampOffset = 0; b.appendBuffer(data); }); }
      this.mix = mix; this.meet();
    } catch (e) { this.trouble(e.message); } finally { if (this.mixing === mix) this.mixing = null; }
    if (this.film?.mix !== mix) this.feed();
  }

  /** What is under the line is there: shown, or played. */
  meet() { if (this.on && this.has(this.at) && this.mix === this.film.mix) this.go(); else if (!this.on) this.video.currentTime = this.at; }

  async seek(t) {
    if (!this.film) return;
    this.at = Math.min(Math.max(0, t), Math.max(0, this.film.length - .001));
    if (this.has(this.at)) { this.still.classList.remove('on'); this.video.currentTime = this.at; if (this.on) this.go(); } else {
      this.video.pause(); this.peek();
    }
    this.feed();
  }
  /** Not made yet: its exact picture alone, at once. */
  async peek() {
    if (this.peeking) { this.again = true; return; } this.peeking = true;
    const at = this.at;
    try {
      const { path } = await call('frame', { film: this.film.id, at });
      const img = new Image(); img.src = '/data/' + path; await img.decode();
      if (!this.has(this.at)) { this.still.src = img.src; this.still.classList.add('on'); }
    } catch {} finally { this.peeking = false; if (this.again) { this.again = false; if (!this.has(this.at)) this.peek(); } }
  }

  play() { if (!this.film?.length) return; if (this.at >= this.film.length - .05) this.at = 0; this.on = true; this.feed(); if (this.has(this.at)) this.meet(); else this.peek(); this.run(); }
  pause() { this.on = false; this.video.pause(); }
  go() {
    if (Math.abs(this.video.currentTime - this.at) > .15) this.video.currentTime = this.at;
    this.video.playbackRate = this.speed; this.still.classList.remove('on');
    if (this.video.paused) this.video.play().catch(() => {});
  }
  run() {
    if (this.running) return; this.running = true;
    let fed = 0;
    const step = (now) => {
      if (!this.on) { this.running = false; return; }
      if (!this.video.paused && this.video.readyState > 1) {
        this.at = this.video.currentTime;
        if (this.video.ended || this.at >= this.film.length - .02) { this.at = this.film.length; this.pause(); this.tick(this.at); this.ended(); this.running = false; return; }
        if (!this.has(this.at)) this.video.pause();
      }
      if (now - fed > 500) { fed = now; this.feed(); }
      this.tick(this.at); requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }
  mute(yes) { this.muted = yes; this.video.muted = yes; }
  close() { this.on = false; this.watch.disconnect(); this.source = null; this.video.removeAttribute('src'); this.video.load(); if (this.url) URL.revokeObjectURL(this.url); this.box.remove(); }
}
