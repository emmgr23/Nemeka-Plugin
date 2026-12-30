"""Voice separation: Mel-Band RoFormer, inference only.

Model by Kimberley Jensen (MIT). Architecture after BS-RoFormer / Mel-Band RoFormer
(Lu et al.; Phil Wang, MIT; ZFTurbo, MIT). Rewritten for Nemeka: one file, no training
code, chunks added as they arrive so a long song does not fill the memory.
"""
import math
import torch
import torch.nn.functional as F
from torch import nn

RATE, N_FFT, HOP, BANDS, DIM, DEPTH, HEADS = 44100, 2048, 441, 60, 384, 6, 8


class Norm(nn.Module):
    def __init__(self, dim):
        super().__init__()
        self.scale = dim ** 0.5
        self.gamma = nn.Parameter(torch.ones(dim))

    def forward(self, x):
        return F.normalize(x, dim=-1) * self.scale * self.gamma


def rotary(n, dim, device):
    f = 1.0 / (10000 ** (torch.arange(0, dim, 2, device=device).float() / dim))
    a = torch.outer(torch.arange(n, device=device).float(), f)
    return a.cos(), a.sin()


def turn(x, cs):
    c, s = cs
    a, b = x[..., 0::2], x[..., 1::2]
    return torch.stack((a * c - b * s, b * c + a * s), -1).flatten(-2)


class Attention(nn.Module):
    def __init__(self):
        super().__init__()
        self.norm = Norm(DIM)
        self.to_qkv = nn.Linear(DIM, 64 * HEADS * 3, bias=False)
        self.to_gates = nn.Linear(DIM, HEADS)
        self.to_out = nn.Sequential(nn.Linear(64 * HEADS, DIM, bias=False))

    def forward(self, x, cs):
        x = self.norm(x)
        b, n, _ = x.shape
        q, k, v = self.to_qkv(x).view(b, n, 3, HEADS, 64).permute(2, 0, 3, 1, 4)
        o = F.scaled_dot_product_attention(turn(q, cs), turn(k, cs), v)
        o = o * self.to_gates(x).transpose(1, 2)[..., None].sigmoid()
        return self.to_out(o.transpose(1, 2).flatten(2))


class Block(nn.Module):
    """One attention layer and its feed forward."""
    def __init__(self):
        super().__init__()
        ff = nn.Module()
        ff.net = nn.Sequential(Norm(DIM), nn.Linear(DIM, DIM * 4), nn.GELU(), nn.Identity(), nn.Linear(DIM * 4, DIM))
        self.layers = nn.ModuleList([nn.ModuleList([Attention(), ff])])
        self.norm = Norm(DIM)

    def forward(self, x, cs):
        att, ff = self.layers[0]
        x = att(x, cs) + x
        return self.norm(ff.net(x) + x)


def mel_bands():
    """Which frequencies belong to which band: the slaney mel filters, without librosa."""
    def to_mel(f):
        return f / (200 / 3) if f < 1000 else 15 + math.log(f / 1000) / (math.log(6.4) / 27)

    def to_hz(m):
        return m * 200 / 3 if m < 15 else 1000 * math.exp(math.log(6.4) / 27 * (m - 15))
    top = to_mel(RATE / 2)
    e = [to_hz(i * top / (BANDS + 1)) for i in range(BANDS + 2)]
    n = N_FFT // 2 + 1
    out = torch.zeros(BANDS, n, dtype=torch.bool)
    for b in range(BANDS):
        for k in range(n):
            f = k * RATE / N_FFT
            out[b, k] = e[b] < f < e[b + 2]
    out[0, 0] = out[-1, -1] = True
    return out


class Voice(nn.Module):
    def __init__(self):
        super().__init__()
        bands = mel_bands()
        idx = bands.nonzero()[:, 1]
        self.where = (idx[:, None] * 2 + torch.arange(2)).flatten()
        self.share = bands.sum(0).repeat_interleave(2).float()
        self.sizes = [int(n) * 4 for n in bands.sum(1)]
        self.layers = nn.ModuleList([nn.ModuleList([Block(), Block()]) for _ in range(DEPTH)])
        self.band_split = nn.Module()
        self.band_split.to_features = nn.ModuleList([nn.Sequential(Norm(n), nn.Linear(n, DIM)) for n in self.sizes])
        est = nn.Module()
        h = DIM * 4
        est.to_freqs = nn.ModuleList([nn.Sequential(nn.Sequential(nn.Linear(DIM, h), nn.Tanh(), nn.Linear(h, h), nn.Tanh(), nn.Linear(h, n * 2)), nn.GLU(-1)) for n in self.sizes])
        self.mask_estimators = nn.ModuleList([est])

    def forward(self, x):
        """(time, band features) -> mask values, same shape."""
        x = torch.stack([m(p) for m, p in zip(self.band_split.to_features, x.split(self.sizes, -1))], 1)
        ct, cb = [tuple(v.to(x.dtype) for v in rotary(n, 64, x.device)) for n in (x.shape[0], x.shape[1])]
        for time, freq in self.layers:
            x = time(x.transpose(0, 1), ct).transpose(0, 1)
            x = freq(x, cb)
        return torch.cat([f(p) for f, p in zip(self.mask_estimators[0].to_freqs, x.unbind(1))], -1)

    def sing(self, audio):
        """(2, samples) on the CPU -> the voice, same shape. The spectrum stays on the CPU."""
        w = torch.hann_window(N_FFT)
        z = torch.stft(audio, N_FFT, HOP, window=w, return_complex=True)           # 2, f, t
        s = torch.view_as_real(z).permute(1, 0, 2, 3).flatten(0, 1)                 # f*2, t, 2
        p = next(self.parameters())
        m = self(s[self.where].permute(1, 0, 2).flatten(1).to(p)).float().cpu()    # t, bands
        m = m.view(m.shape[0], -1, 2).permute(1, 0, 2)
        mask = torch.zeros_like(s).index_add_(0, self.where, m) / self.share[:, None, None]
        y = torch.view_as_complex(s.contiguous()) * torch.view_as_complex(mask)
        y = y.view(-1, 2, s.shape[1]).transpose(0, 1).clone()
        y[:, 0] = 0
        return torch.istft(y, N_FFT, HOP, window=w, length=audio.shape[-1])


def load(path, device="cpu", dtype=torch.float32):
    from safetensors.torch import load_file
    t = {k: v.float() for k, v in load_file(path).items()}
    for k in [k for k in t if k.endswith("to_q.weight")]:
        b = k[:-len("to_q.weight")]
        t[b + "to_qkv.weight"] = torch.cat([t.pop(b + f"to_{c}.weight") for c in "qkv"])
    m = Voice()
    missing, extra = m.load_state_dict({k: v for k, v in t.items() if "rotary_embed" not in k}, strict=False)
    if missing or extra:
        raise RuntimeError(f"The voice model does not match: {missing[:2]} {extra[:2]}")
    return m.to(device=device, dtype=dtype).eval()


@torch.inference_mode()
def separate(model, mix, tick=lambda x: None, size=352800, overlap=2):
    """(2, n) on the CPU -> the voice. Overlapping pieces with soft edges."""
    n, step = mix.shape[-1], size // overlap
    pad = size - step
    x = F.pad(mix[None], (pad, pad), mode="reflect" if n > pad else "constant")[0]
    win = torch.hann_window(size, periodic=True).clamp(min=1e-4)
    out, tot = torch.zeros_like(x), torch.zeros(x.shape[-1])
    starts = range(0, x.shape[-1] - pad, step)
    for i, a in enumerate(starts):
        part = x[:, a:a + size]
        m = part.shape[-1]
        y = model.sing(F.pad(part, (0, size - m)))[:, :m]
        out[:, a:a + m] += y * win[:m]
        tot[a:a + m] += win[:m]
        tick((i + 1) / len(starts))
    return (out / tot)[:, pad:pad + n]
