"""Nemeka's music engine: a song in, its tracks and its notes out. Runs on this Mac only.

  python nemeka_music.py get    --models DIR
  python nemeka_music.py work   --models DIR --song FILE --out DIR [--midi 0] [--name NAME]

One JSON object per line on stdout: {"step", "part"} while it works, then {"done"} or {"error"}.

Voice: Mel-Band RoFormer (Kimberley Jensen, MIT). Bass, drums, rest: HTDemucs (Meta, MIT code).
Chords and melody: YourMT3+ (Sungkyun Chang et al., Apache-2.0) through mt3-infer (MIT).
Which notes are really played, bass line, drum hits, how loud each note is, tempo and key: written for Nemeka.
"""
import argparse, contextlib, hashlib, json, math, os, shutil, subprocess, sys, tempfile, time, urllib.request, warnings
from pathlib import Path

os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
os.environ["HF_HUB_OFFLINE"] = "1"
warnings.filterwarnings("ignore")
import logging
logging.disable(logging.WARNING)

HF = "https://huggingface.co/"
FILES = [
    dict(name="voice.safetensors", size=456483463, sha="312c38e5b698f8dfaa4d6064e8f79010744825828917871a9d22673a43eb7fe5", url=HF + "mlx-community/mel-roformer-kim-vocal-2-mlx/resolve/64cbfcb004e39430e5f584552c05949440ec39ce/model.safetensors"),
    dict(name="955717e8.safetensors", size=84025440, sha="d9fa14133cfcc034a6758923bb3a8ca9f8dfd0b582134643bbf83f72c17576dd", url=HF + "adefossez/HTDemucs/resolve/cbc8a9b1a87023b7fd74e7b3412e6321c0eab003/955717e8.safetensors"),
    dict(name="notes.ckpt", size=561544628, sha="ae38e415c79efd5592dcb9b658cdb99ddb11d4c4e1eaa364cab04a052473fc25", url=HF + "spaces/mimbres/YourMT3/resolve/5e66c1ea173a8186e0d20432b841d3180cc015b5/amt/logs/2024/mc13_256_g4_all_v7_mt3f_sqr_rms_moe_wf4_n8k2_silu_rope_rp_b36_nops/checkpoints/last.ckpt"),
]
RATE = 44100
OUT = sys.stdout


TIMES, _at = {}, [None, time.time()]


def say(**k):
    if k.get("step") != _at[0]:                # how long each step took, for the log
        if _at[0]:
            TIMES[_at[0]] = round(time.time() - _at[1], 1)
        _at[:] = [k.get("step"), time.time()]
    OUT.write(json.dumps(k) + "\n")
    OUT.flush()


class Trouble(Exception):
    """Something to tell the user in plain words."""


# --- The models -----------------------------------------------------------------------------

def context():
    import ssl
    try:
        import certifi
        return ssl.create_default_context(cafile=certifi.where())
    except ImportError:
        return ssl.create_default_context()


def get(models: Path):
    """Each file goes to a .part, resumes where it stopped, and takes its name only once verified."""
    models.mkdir(parents=True, exist_ok=True)
    total, before = sum(f["size"] for f in FILES), 0
    if shutil.disk_usage(models).free < total + 2_000_000_000:
        raise Trouble("There is not enough free space on this Mac for the music models (1.1 GB).")
    for f in FILES:
        final, part = models / f["name"], models / (f["name"] + ".part")
        if not (final.exists() and final.stat().st_size == f["size"]):
            for attempt in range(4):
                have = part.stat().st_size if part.exists() else 0
                if have > f["size"]:
                    part.unlink()
                    have = 0
                if have < f["size"]:
                    try:
                        req = urllib.request.Request(f["url"], headers={"Range": f"bytes={have}-"} if have else {})
                        with urllib.request.urlopen(req, timeout=60, context=context()) as r, open(part, "ab" if r.status == 206 else "wb") as o:
                            if r.status != 206:
                                have = 0
                            last = 0
                            while chunk := r.read(1 << 20):
                                o.write(chunk)
                                have += len(chunk)
                                if time.time() - last > .3:
                                    last = time.time()
                                    say(step="download", part=(before + have) / total)
                    except OSError as e:
                        if attempt == 3:
                            raise Trouble(f"The download stopped: {e}. Try again, it goes on where it stopped.")
                        time.sleep(2 * (attempt + 1))
                        continue
                if part.stat().st_size < f["size"]:
                    continue
                h = hashlib.sha256()
                with open(part, "rb") as i:
                    while chunk := i.read(1 << 22):
                        h.update(chunk)
                if h.hexdigest() == f["sha"]:
                    part.replace(final)
                    break
                part.unlink()   # damaged: from the start
            else:
                raise Trouble(f"{f['name']} arrived damaged twice. Try again later.")
        before += f["size"]
        say(step="download", part=before / total)


# --- The song -------------------------------------------------------------------------------

def read(path: Path):
    """Any sound this Mac can open, as (2, n) floats at 44.1 kHz."""
    import numpy as np, soundfile as sf, soxr
    try:
        y, sr = sf.read(str(path), dtype="float32", always_2d=True)
    except Exception:
        if not shutil.which("afconvert"):
            raise Trouble(f"{path.name} could not be read as a sound.")
        with tempfile.TemporaryDirectory() as d:
            w = Path(d) / "song.wav"
            r = subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEF32@44100", str(path), str(w)], capture_output=True, text=True)
            if r.returncode or not w.exists():
                raise Trouble(f"{path.name} could not be read as a sound. It may be protected or damaged.")
            y, sr = sf.read(str(w), dtype="float32", always_2d=True)
    if len(y) < sr:
        raise Trouble(f"{path.name} is shorter than one second.")
    if len(y) > sr * 60 * 30:
        raise Trouble(f"{path.name} lasts {len(y) // sr // 60} minutes. The limit is 30.")
    y = y[:, :2] if y.shape[1] >= 2 else np.repeat(y[:, :1], 2, 1)
    if sr != RATE:
        y = soxr.resample(y, sr, RATE, quality="VHQ")
    if not np.isfinite(y).all() or np.abs(y).max() < 1e-4:
        raise Trouble(f"{path.name} is silent.")
    return y.T.astype("float32")


def device():
    import torch
    return "mps" if torch.backends.mps.is_available() else "cpu"


FELL = []      # what the graphics chip could not do


def on_best(work):
    """The graphics chip, or the processor if one operation is missing there."""
    d = device()
    try:
        return work(d)
    except (RuntimeError, NotImplementedError, TypeError) as e:
        if d == "cpu":
            raise
        print(f"on {d}: {e}; again on the processor", file=sys.stderr)
        FELL.append(f"{type(e).__name__}: {str(e)[:160]}")
        return work("cpu")


def split_voice(models, mix):
    import torch, nemeka_music_voice as nv
    x = torch.from_numpy(mix)
    return on_best(lambda d: nv.separate(nv.load(models / "voice.safetensors", d), x, lambda p: say(step="voice", part=p))).numpy()


def split_rest(models, inst):
    """Bass, drums, everything else. What it still hears as voice (a choir, a synth) goes with the rest."""
    import torch
    from demucs.hf import load_safetensors_model
    from demucs.apply import apply_model
    m = load_safetensors_model(models / "955717e8.safetensors")
    x = torch.from_numpy(inst)
    ref = x.mean(0)
    mean, std = ref.mean(), ref.std() + 1e-8
    seg = int(m.segment * RATE * .75)
    n = max(1, math.ceil(x.shape[-1] / seg))
    seen = [0]

    def run(d):
        seen[0] = 0
        m.to(d).eval()

        def count(*_):
            seen[0] += 1
            say(step="tracks", part=min(1, seen[0] / n))
        hook = m.register_forward_hook(count)
        try:
            with torch.inference_mode():
                return apply_model(m, ((x - mean) / std)[None], device=d, shifts=0, overlap=.25)[0].cpu()
        finally:
            hook.remove()
    y = on_best(run) * std
    s = {k: y[i].numpy() for i, k in enumerate(m.sources)}
    rest = inst - s["bass"] - s["drums"]
    return s["bass"], s["drums"], rest


# --- The notes ------------------------------------------------------------------------------
# A note is [start, end, pitch, how loud 0..1, program]; program 128 is the drums.

def single_notes(y, low, high, program):
    """One note at a time, followed by its pitch: far surer than a model made for chords. The bass, or a voice alone."""
    import numpy as np, librosa
    sr, hop = 22050, 256
    y = librosa.resample(y.mean(0), orig_sr=RATE, target_sr=sr)
    r = librosa.feature.rms(y=y, frame_length=1024, hop_length=hop)[0]
    if r.max() < 3e-3:
        return []
    r = r / np.percentile(r, 99.5)
    f0, _, _ = librosa.pyin(y, fmin=low, fmax=high, sr=sr, frame_length=4096, hop_length=hop)
    say(step="notes", part=.12)
    on = librosa.onset.onset_detect(y=y, sr=sr, hop_length=hop, backtrack=True, delta=.06, wait=4)
    midi = np.where(np.isnan(f0), -1, np.round(librosa.hz_to_midi(np.where(np.isnan(f0), 1, f0)))).astype(int)
    cuts, out = sorted(set(on.tolist()) | {0, len(midi)}), []
    for a, b in zip(cuts, cuts[1:]):
        loud = r[a:b] > .08
        seg = midi[a:b]
        v = seg[loud[:len(seg)] & (seg > 0)]
        if loud.sum() < 4 or len(v) < 4:
            continue
        p = int(np.bincount(v).argmax())
        e = a + int(np.where(loud)[0].max())
        out.append([a * hop / sr, max(e * hop / sr, a * hop / sr + .05), p, float(min(1, r[a:b].max())), program])
    return out


def followed(y):
    """The pitch of a sound heard as one line, every 12 ms, its level, and how much of the sound that line explains (0..1)."""
    import numpy as np, librosa
    sr, hop, size = 22050, 256, 2048
    y = librosa.resample(y.mean(0), orig_sr=RATE, target_sr=sr)
    f0, _, _ = librosa.pyin(y, fmin=60, fmax=2100, sr=sr, frame_length=size, hop_length=hop)
    S = np.abs(librosa.stft(y, n_fft=size, hop_length=hop)) ** 2
    n = min(len(f0), S.shape[1])
    f0, S, e = f0[:n], S[:, :n], S[:, :n].sum(0)
    f, held = np.arange(S.shape[0]) * sr / size, []
    for t in np.where(e > np.percentile(e, 95) * .01)[0]:
        if np.isnan(f0[t]):
            held.append(0)
            continue
        h = np.round(f / f0[t])
        near = np.abs(f - h * f0[t]) <= np.maximum(26, f * .02)
        # two notes a third apart share a common pitch far below, where nothing sounds: that is not one line
        sounds = S[near & (h >= 1) & (h <= 2), t].sum() > .03 * e[t]
        held.append(S[near & (h >= 1), t].sum() / e[t] if sounds else 0)
    return f0, 10 * np.log10(e + 1e-12), float((np.array(held) > .9).mean()) if held else 0.0


def line_notes(f0, level):
    """The line cut into notes: another pitch held 50 ms, or the same one struck again. [start, end, pitch]"""
    import numpy as np
    from scipy.ndimage import median_filter
    n, step = len(f0), 256 / 22050
    db = level - np.percentile(level, 98)
    p = median_filter(np.round(np.where(np.isnan(f0), -1, 12 * np.log2(np.where(np.isnan(f0), 440, f0) / 440) + 69)).astype(int), 5)
    ok, out, cur, t = (p > 0) & (db > -32), [], None, 0
    while t < n:
        if not ok[t]:
            if cur:
                out.append(cur)
            cur, t = None, t + 1
            continue
        back = max(0, t - 5)
        if cur is None:
            cur = [t, t, p[t]]
        elif p[t] != cur[2]:
            if t + 4 <= n and (p[t:t + 4] == p[t]).all() and ok[t:t + 4].all():
                out.append(cur)
                cur = [t, t, p[t]]
        elif db[t] - db[back:t + 1].min() > 9 and t - cur[0] > 6:
            k = max(cur[0] + 1, back + int(np.argmin(db[back:t + 1])))
            out.append([cur[0], k, cur[2]])
            cur, t = [k, t, p[t]], t + 5
        cur[1] = min(t, n - 1)
        t += 1
    if cur:
        out.append(cur)
    return [[a * step, (b + 1) * step, int(q)] for a, b, q in out if b - a >= 4]


def one_voice(notes, y):
    """A flute, a whistle, a synth lead: one note at a time, and YourMT3+ misses many of them or hears them an octave off.

    When the sound really is one line, the notes it did not hear come from the line itself. Set on 24 short pieces played with
    one soundfont, judged on 23 others with another: one line, 70 before and 92 after out of 100; chords, two voices, not one
    note changed.
    """
    import numpy as np
    shared = lambda a, b: min(a[1], b[1]) - max(a[0], b[0])
    order = sorted(notes)
    crossed = sum(any(shared(a, b) > max(.06, .4 * min(a[1] - a[0], b[1] - b[0])) for b in order[i + 1:i + 8]) for i, a in enumerate(order))
    if crossed > .25 * len(order):
        return notes
    f0, level, share = followed(y)
    if share < .8:
        return notes
    line = line_notes(f0, level)
    if not line:
        return notes
    twin = [max(line, key=lambda q: shared(q, n)) for n in order]
    twin = [q if shared(q, n) > .6 * (n[1] - n[0]) else None for q, n in zip(twin, order)]
    off = [abs(q[2] - n[2]) in (12, 24) for q, n in zip(twin, order) if q]
    kept = []
    for q, n in zip(twin, order):
        n = list(n)
        if q and sum(off) > .4 * len(off) and abs(q[2] - n[2]) in (12, 24):
            n[2] = q[2]
        if not any(m[2] == n[2] and abs(m[0] - n[0]) < .06 for m in kept):
            kept.append(n)
    program = max({n[4] for n in kept}, key=[n[4] for n in kept].count) if kept else 73
    missed = [[a, b, p, .7, program] for a, b, p in line
              if sum(max(0, shared((a, b), n)) for n in kept) < .35 * (b - a) and not any(n[2] == p and abs(n[0] - a) < .1 for n in kept)]
    return sorted(kept + missed)


def drum_notes(y):
    """Kick, snare, hi-hat, each heard on its own even when they fall together.

    The sound is explained as a sum of three shapes that start generic and bend towards this kit.
    Set on half of IDMT-SMT-Drums (95 loops written down by hand), judged on the other half:
    kick 95, snare 88, hi-hat 96 out of 100, where YourMT3+ gave 92, 75, 90 on fifteen of them.
    """
    import numpy as np, librosa
    y, hop = y.mean(0), 441
    if np.abs(y).max() < 3e-3:
        return []
    mel = librosa.filters.mel(sr=RATE, n_fft=2048, n_mels=72, fmin=25, fmax=18000)
    f = np.log(librosa.mel_frequencies(n_mels=74, fmin=25, fmax=18000)[1:-1])
    shape = lambda *p: np.exp(np.interp(f, np.log([q[0] for q in p]), [q[1] for q in p]))
    first = np.stack([shape((25, -1), (50, 1), (100, 1), (180, -1.5), (500, -4), (3000, -5), (18000, -7)),
                      shape((25, -6), (110, -2), (180, 1), (400, .5), (1000, -.3), (5000, -.3), (9000, -1), (18000, -3)),
                      shape((25, -8), (1000, -6), (3000, -3), (6000, -.5), (9000, .6), (14000, .6), (18000, -.5))], 1)
    first = (first / first.sum(0)) ** .7
    first /= first.sum(0)
    X = mel @ np.abs(librosa.stft(y, n_fft=2048, win_length=1024, hop_length=hop)) + 1e-9
    X = (X / np.percentile(X.sum(0), 99)) ** .7
    W, H = first.copy(), np.full((3, X.shape[1]), .1)
    for k in range(30):
        H *= (W.T @ (X / (W @ H + 1e-9))) / (W.sum(0)[:, None] + 1e-9)
        W *= ((X / (W @ H + 1e-9)) @ H.T) / (H.sum(1)[None] + 1e-9)
        W /= W.sum(0) + 1e-9
        bend = min(.8, (k / 30) ** 3)
        W = (1 - bend) * first + bend * W
    top, out = H.sum(0).max(), []
    #       part, key, how sharp the attack, how loud at least, and against which other part
    for j, key, sharp, least, other, share in ((0, 36, .3, .1, 1, .6), (1, 38, .6, .4, 0, 1.6), (2, 42, .12, 0, 1, 0)):
        rise = np.zeros(H.shape[1])
        rise[1:-1] = np.maximum(0, H[j, 2:] - H[j, :-2])
        rise /= np.percentile(rise, 99.7) + 1e-9
        found = []
        for p in librosa.util.peak_pick(rise, pre_max=3, post_max=3, pre_avg=12, post_avg=12, delta=sharp, wait=5):
            w = slice(max(0, p - 1), p + 5)
            v = H[j, w].max()
            if v >= least * top and v >= share * H[other, w].max():
                found.append((p, v))
        loud = np.percentile([v for _, v in found], 90) if found else 1
        out += [[p * hop / RATE, p * hop / RATE + .08, key, float(min(1, (.75 if j == 2 else .95) * (v / loud) ** .6)), 128] for p, v in found]
    return sorted(out)


AT_ONCE = 32           # windows heard together: half the time of eight, the same notes


class Ear:
    """YourMT3+, loaded once."""

    def __init__(self, path, d):
        import torch
        import mt3_infer.models.yourmt3.utils as u
        from mt3_infer.adapters.yourmt3 import YourMT3Adapter
        from mt3_infer.models.yourmt3.utils import event_codec, tokenizer, note_event_dataclasses, task_manager
        import numpy as np
        # The file is opened with a short list of what may be built from it, nothing else.
        keep, plain = sys.modules.get("utils"), torch.load
        allowed = [event_codec.FastCodec, tokenizer.NoteEventTokenizer, note_event_dataclasses.Event, note_event_dataclasses.EventRange,
                   task_manager.TaskManager, np.dtype, np.ndarray, np.dtypes.Float32DType, np.dtypes.Float64DType, np.dtypes.Int64DType,
                   np.dtypes.Int32DType, np.dtypes.Int16DType, np.dtypes.BoolDType,
                   (np._core.multiarray._reconstruct, "numpy.core.multiarray._reconstruct"), (np._core.multiarray.scalar, "numpy.core.multiarray.scalar")]
        named = [(c, c.__module__.replace("mt3_infer.models.yourmt3.", "") + "." + c.__name__) if not isinstance(c, tuple) and "mt3_infer" in c.__module__ else c for c in allowed]
        self.a = YourMT3Adapter(model_key="yptf_moe_nops")
        sys.modules["utils"] = u
        try:
            with torch.serialization.safe_globals(named), contextlib.redirect_stdout(sys.stderr):
                torch.load = lambda f, **k: plain(f, **{**k, "weights_only": True})
                self.a.load_model(str(path), device=d)
        finally:
            torch.load = plain
            if keep is None:
                sys.modules.pop("utils", None)
            else:
                sys.modules["utils"] = keep

    def hear(self, y, tick):
        """Mono at 16 kHz -> notes."""
        import numpy as np, torch
        from mt3_infer.models.yourmt3.utils.event2note import merge_zipped_note_events_and_ties_to_notes as join
        from mt3_infer.models.yourmt3.utils.note2event import mix_notes
        m = self.a.model
        with torch.inference_mode(), contextlib.redirect_stdout(sys.stderr):
            x = self.a.preprocess(y.astype("float32"), 16000).to(self.a.device_str)
            got = []
            for i in range(0, len(x), AT_ONCE):
                got += m.inference_file(bsz=AT_ONCE, audio_segments=x[i:i + AT_ONCE])[0]
                tick(min(1, (i + AT_ONCE) / len(x)))
            k = m.audio_cfg["input_frames"] / m.audio_cfg["sample_rate"]
            starts = [k * i for i in range(len(x))]
            per = [join(m.task_manager.detokenize_list_batches([a[:, c, :] for a in got], starts, return_events=True)[0])[0]
                   for c in range(m.task_manager.num_decoding_channels)]
            notes = mix_notes(per)
        return [[max(0.0, n.onset), max(n.offset, n.onset + .05), int(n.pitch), .7, 128 if n.is_drum else int(n.program)] for n in notes]


def twice(ear, y, tick):
    """The same sound heard two times, the second one half a window later: a window cuts the held notes elsewhere."""
    import numpy as np
    late = 1.024
    a = ear.hear(y, lambda p: tick(p / 2))
    b = ear.hear(np.concatenate([np.zeros(round(late * 16000), "float32"), y]), lambda p: tick(.5 + p / 2))
    return [a, [[max(0.0, n[0] - late), max(.05, n[1] - late), *n[2:]] for n in b]]


def loudness(notes, y, sr=16000):
    """How hard each note was played, heard in the sound: the model itself does not say."""
    import numpy as np, librosa
    if not notes:
        return notes
    hop = 256
    C = np.abs(librosa.cqt(y, sr=sr, hop_length=hop, fmin=librosa.midi_to_hz(21), n_bins=88, bins_per_octave=12))
    v = []
    for a, b, p, _, _ in notes:
        i, k = int(a * sr / hop), min(87, max(0, p - 21))
        w = C[k, max(0, i):max(1, i + 10)]
        v.append(float(w.max()) if len(w) else 0.0)
    v = np.log(np.array(v) + 1e-6)
    lo, hi = np.percentile(v, 5), np.percentile(v, 95)
    for n, x in zip(notes, np.clip((v - lo) / max(1e-6, hi - lo), 0, 1)):
        n[3] = .4 + .5 * float(x)
    return notes


def tempo(notes, y):
    """A first guess by the beat, then the exact value that puts the most attacks on a sixteenth."""
    import numpy as np, librosa
    env = librosa.onset.onset_strength(y=y, sr=16000, hop_length=256)
    guess = float(np.atleast_1d(librosa.feature.tempo(onset_envelope=env, sr=16000, hop_length=256))[0])
    t = np.array([n[0] for n in notes])
    if len(t) < 24:
        return round(guess, 1), False
    grid = np.arange(guess * .95, guess * 1.05, .02)
    fit = np.abs(np.exp(2j * np.pi * t[None] * (grid[:, None] / 60 * 4)).mean(1))
    best, sure = float(grid[fit.argmax()]), float(fit.max())
    # The same grid from start to end: a song that changes tempo half way keeps a good average and a wrong grid.
    parts = [t[(t >= a) & (t < a + 20)] for a in np.arange(t.min(), t.max(), 20)]
    held = [abs(np.exp(2j * np.pi * p * best / 60 * 4).mean()) > .3 for p in parts if len(p) >= 12]
    if sure < .25 or np.mean(held or [False]) < .8:
        return round(guess, 1), False
    # 78 or 156? The snare answers: it falls every second beat. Without one, the slower reading of a fast tempo.
    snare = np.array([n[0] for n in notes if n[4] == 128 and n[2] == 38])
    gap = float(np.median(np.diff(snare))) if len(snare) >= 8 else 0
    choices = [b for b in (best / 4, best / 2, best, best * 2, best * 4) if 55 <= b <= 200]
    best = min(choices, key=lambda b: abs(math.log2(b * gap / 120))) if gap > 0 else next(b for b in choices if b >= 70)
    return (float(round(best)) if abs(best - round(best)) < .08 else round(best, 2)), True


def key(notes):
    """Krumhansl and Kessler: which key the notes weigh towards."""
    import numpy as np
    h = np.zeros(12)
    for a, b, p, _, g in notes:
        if g != 128:
            h[p % 12] += min(2, b - a)
    if h.sum() < 4:
        return None
    maj = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    mino = [6.33, 2.68, 3.52, 5.38, 2.6, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
    names = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "G#", "A", "Bb", "B"]
    return max((float(np.corrcoef(h, np.roll(m, k))[0, 1]), f"{names[k]} {w}") for k in range(12) for m, w in ((maj, "major"), (mino, "minor")))[1]


FAMILIES = [(8, "Piano", 0), (16, "Bells", 11), (24, "Organ", 16), (32, "Guitar", 25), (40, "Low line", 33), (52, "Strings", 48), (56, "Voices", 52),
            (64, "Brass", 61), (72, "Sax", 65), (80, "Flute", 73), (88, "Lead", 81), (96, "Pad", 89), (128, "Voices", 52)]


def family(p):
    if p in (2, 4, 5):
        return "Electric piano", 4
    return next((n, g) for top, n, g in FAMILIES if p < top)


def by_instrument(notes):
    """One track per instrument. A handful of notes is a mistake of the ear, not an instrument: they join the main one."""
    tracks = {}
    for n in notes:
        tracks.setdefault(family(n[4]), []).append(n)
    if not tracks:
        return []
    order = sorted(tracks, key=lambda k: -len(tracks[k]))
    floor = max(8, .06 * len(notes))
    for k in order[1:]:
        if len(tracks[k]) < floor:
            tracks[order[0]] += tracks.pop(k)
    return [(k[0], k[1], sorted(tracks[k])) for k in order if k in tracks]


def write_midi(path, tracks, bpm):
    import mido
    f = mido.MidiFile(ticks_per_beat=480)
    head = mido.MidiTrack()
    head += [mido.MetaMessage("set_tempo", tempo=mido.bpm2tempo(bpm)), mido.MetaMessage("time_signature", numerator=4, denominator=4)]
    f.tracks.append(head)
    ch = [c for c in range(16) if c != 9]
    for i, (name, program, notes) in enumerate(tracks):
        t, drums = mido.MidiTrack(), program == 128
        c = 9 if drums else ch[i % 15]
        t.append(mido.MetaMessage("track_name", name=name))
        if not drums:
            t.append(mido.Message("program_change", channel=c, program=program))
        ev, last = [], {}
        at = lambda s: max(0, round(s * bpm / 60 * 480))
        notes = sorted(notes)
        for j, n in enumerate(notes):       # the same key never overlaps itself
            if n[2] in last:
                q = notes[last[n[2]]]
                q[1] = min(q[1], n[0] - .005)
            last[n[2]] = j
        for a, b, p, v, _ in notes:
            ev += [(at(a), 1, p, max(1, min(127, round(v * 127)))), (max(at(b), at(a) + 1), 0, p, 0)]
        now = 0
        for when, on, p, v in sorted(ev):
            t.append(mido.Message("note_on" if on else "note_off", channel=c, note=p, velocity=v, time=when - now))
            now = when
        f.tracks.append(t)
    f.save(str(path))


def is_band(inst, drums):
    """A piano or a guitar alone has no drums: there is nothing to take apart, and the low notes belong to the same hands."""
    return float((drums ** 2).mean()) > float((inst ** 2).mean()) * 3e-3 + 1e-9


def notes_of(models, inst, bass, drums, rest, band):
    """A band: each part by the method that hears it best. An instrument alone: the whole sound at once."""
    import numpy as np, soxr
    b = single_notes(bass, 30, 330, 33) if band else []
    say(step="notes", part=.2)
    d = drum_notes(drums) if band else []
    say(step="notes", part=.25)
    r = soxr.resample((rest if band else inst).mean(0), RATE, 16000).astype("float32")
    if np.sqrt((r ** 2).mean()) > 2e-3:
        import nemeka_music_notes as judge
        o = on_best(lambda d: twice(Ear(models / "notes.ckpt", d), r, lambda p: say(step="notes", part=.25 + .7 * p)))
        o = judge.real([[n for n in p if n[4] != 128] for p in o], r)
        if not band:
            o = one_voice(o, inst)
        o = loudness([n for n in o if n[2] >= 45 or not band], r)
    else:
        o = []
    return b, d, o


# --- The whole thing ------------------------------------------------------------------------

def peaks(y, n=120):
    """The shape of a track, as one letter per bar."""
    import numpy as np
    m = np.abs(y).max(0)
    m = np.array([c.max() if len(c) else 0 for c in np.array_split(m, n)])
    return m


def work(models: Path, song: Path, out: Path, name: str, midi: bool):
    import numpy as np, soundfile as sf
    for f in FILES:
        if not (models / f["name"]).exists():
            raise Trouble("The music models are not on this Mac yet.")
    t0 = time.time()
    say(step="read", part=0)
    mix = read(song)
    voice = split_voice(models, mix)
    inst = mix - voice
    sung = 10 * math.log10((voice ** 2).mean() / (mix ** 2).mean() + 1e-12) > -28
    if not sung:
        inst = mix
    say(step="tracks", part=0)
    bass, drums, rest = split_rest(models, inst)
    alone = sung and (inst ** 2).mean() < (mix ** 2).mean() * 1e-2      # someone sings or hums, nothing else
    band = not alone and is_band(inst, drums)
    tracks = [("Instrumental", inst)] * (sung and not alone) + [("Voice", voice)] * sung
    tracks += [("Bass", bass), ("Drums", drums), ("Everything else", rest)] if band else [] if sung else [("The whole sound", mix)]
    loud = max(1.0, max(float(np.abs(y).max()) for _, y in tracks) / .999)
    work_dir = Path(tempfile.mkdtemp(prefix=".nemeka-music-", dir=out.parent))
    try:
        shapes = [peaks(y) for _, y in tracks]
        top = max(float(s.max()) for s in shapes) or 1
        done = []
        for (n, y), s in zip(tracks, shapes):
            if n not in ("Instrumental", "Voice") and np.sqrt((y ** 2).mean()) < 1e-3:
                continue
            sf.write(str(work_dir / f"{n}.wav"), (y / loud).T, RATE, subtype="PCM_16")
            done.append(dict(name=n, file=f"{n}.wav", shape="".join(chr(48 + min(60, round(60 * float(x) / top))) for x in s)))
        info = dict(seconds=round(mix.shape[1] / RATE, 1), tracks=done, voice=sung)
        if midi:
            say(step="notes", part=0)
            if alone:
                b, d, o = [], [], [[*n[:4], 53] for n in single_notes(voice, 70, 1100, 53)]
            else:
                b, d, o = notes_of(models, inst, bass, drums, rest, band)
            say(step="save", part=0)
            import soxr
            bpm, steady = tempo(b + d + o, soxr.resample(inst.mean(0), RATE, 16000))
            parts = by_instrument(o) + ([("Bass", 33, b)] if len(b) > 3 else []) + ([("Drums", 128, d)] if len(d) > 3 else [])
            if parts:
                write_midi(work_dir / f"{name}.mid", parts, bpm)
                info.update(midi=f"{name}.mid", bpm=bpm, steady=steady, key=key(b + o),
                            parts=[dict(name=n, notes=len(x)) for n, _, x in parts])
        out.mkdir(parents=True, exist_ok=True)
        for f in work_dir.iterdir():
            f.replace(out / f.name)
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)
    say(done=dict(info, took=round(time.time() - t0, 1), device=device(), times=TIMES, fell=FELL))


def main():
    a = argparse.ArgumentParser()
    a.add_argument("what", choices=["get", "work"])
    a.add_argument("--models", type=Path, required=True)
    a.add_argument("--song", type=Path)
    a.add_argument("--out", type=Path)
    a.add_argument("--name", default="Song")
    a.add_argument("--midi", type=int, default=1)
    k = a.parse_args()
    global OUT
    OUT, sys.stdout = sys.stdout, sys.stderr      # what the libraries print never mixes with the answers
    try:
        if k.what == "get":
            get(k.models)
            say(done={})
        else:
            work(k.models, k.song, k.out, k.name, bool(k.midi))
    except Trouble as e:
        say(error=str(e))
        return 1
    except MemoryError:
        say(error="This Mac ran out of memory. Close a local model and try again.")
        return 1
    except Exception as e:
        import traceback
        traceback.print_exc()
        say(error=f"The music engine stopped: {type(e).__name__}: {str(e)[:200]}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
