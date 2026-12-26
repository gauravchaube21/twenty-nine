#!/usr/bin/env python3
"""Synthesised sound effects, one set per theme -> audio/<theme>/<name>.ogg. make_sfx.py [theme ...]"""
import os, subprocess, sys
import numpy as np
SR = 44100
# tone: partials (ratio, level, decay s) of the theme's instrument; scale in semitones from root; card: paper brightness 0..1
THEMES = {
 "pearl":     dict(root=349.2, scale=[0, 4, 7, 9, 12, 16], card=.47, tone=[(1, 1, 1.15), (2, .28, .65), (3.98, .16, .4), (6.1, .06, .16)], air=.025),
 "veranda":   dict(root=293.7, scale=[0, 4, 7, 9, 12, 16], card=.35, tone=[(1, 1, .9), (2, .35, .5), (3.9, .18, .18)], air=.06),
 "marble":    dict(root=349.2, scale=[0, 3, 7, 10, 12, 15], card=.6, tone=[(1, 1, 1.4), (2.01, .5, 1.0), (3.02, .3, .6), (5.4, .12, .3)], air=.02),
 "kite":      dict(root=392.0, scale=[0, 4, 7, 9, 12, 16], card=.85, tone=[(1, 1, .5), (2, .55, .35), (3, .2, .2), (4.1, .1, .1)], air=.08),
 "limonaia":  dict(root=329.6, scale=[0, 4, 7, 9, 12, 16], card=.6, tone=[(1, 1, .8), (2, .6, .5), (3, .35, .3), (4.02, .2, .2), (5, .1, .12)], air=.03),
 "nightmail": dict(root=233.1, scale=[0, 4, 7, 9, 12, 14], card=.5, tone=[(1, 1, .7), (4, .35, .35), (6.3, .1, .12)], air=.03),
}
def t(d): return np.arange(int(SR * d)) / SR
def band(n, lo, hi, rng):
    f = np.fft.rfft(rng.standard_normal(n)); q = np.fft.rfftfreq(n, 1 / SR)
    f *= 1 / (1 + (lo / np.maximum(q, 1)) ** 4) / (1 + (q / hi) ** 4)
    x = np.fft.irfft(f, n); return x / np.abs(x).max()
def put(buf, x, at, g=1.0):
    i = int(at * SR); e = min(len(buf), i + len(x)); buf[i:e] += g * x[:e - i]
def note(th, semi, d=1.6):
    x = t(d); f = th["root"] * 2 ** (semi / 12)
    y = sum(a * np.sin(2 * np.pi * f * r * x) * np.exp(-x / dec) for r, a, dec in th["tone"] if f * r < 16000)
    return y * np.minimum(x / .004, 1) * np.minimum((d - x) / .05, 1)
def slide(th, d, rng):
    n = int(d * SR); x = np.linspace(0, 1, n); hi = 2500 + 5500 * th["card"]
    return band(n, 700, hi, rng) * np.sin(np.pi * x ** .6) ** 1.5
def tap(th, rng, weight=1.0):
    x = t(.14); y = band(len(x), 300, 3000 + 5000 * th["card"], rng) * np.exp(-x / .012)
    return y * .8 + weight * .7 * np.sin(2 * np.pi * (130 * np.exp(-x * 9) + 60) * x) * np.exp(-x / .035)
def make(th, rng):
    s = th["scale"]; out = {}
    def buf(d): return np.zeros(int(d * SR))
    b = buf(1.25)
    for k in range(26): put(b, tap(th, rng, .15), .05 + .5 * (k / 26) ** .85, .25 + .3 * rng.random())
    put(b, slide(th, .35, rng), .62, .6); put(b, tap(th, rng), .98, .8); out["shuffle"] = b
    b = buf(.26); put(b, slide(th, .13, rng), 0, .55); put(b, tap(th, rng, .5), .1, .5); out["deal"] = b
    b = buf(.14); put(b, slide(th, .11, rng), 0, .3); out["lift"] = b
    b = buf(.34); put(b, slide(th, .1, rng), 0, .45); put(b, tap(th, rng, 1.2), .08, 1); out["play"] = b
    b = buf(.6)
    for k in range(4): put(b, slide(th, .24, rng), k * .05, .45)
    put(b, tap(th, rng, .8), .36, .6); out["sweep"] = b
    def tune(seq, d, extra=0.):
        b = buf(d)
        for at, semi, g in seq: put(b, note(th, semi, min(1.8, d - at)), at, g)
        if th["air"]: b += th["air"] * .3 * band(len(b), 800, 5000, rng) * np.exp(-t(d) / .5)[:len(b)]
        return b
    out["button"] = tune([(0, s[4], .4)], .3)
    out["bid"] = tune([(0, s[2], .6), (.09, s[4], .6)], .8)
    out["pass"] = tune([(0, s[0] - 12, .5)], .5)
    b = tune([(.12, s[0] - 12, .6), (.12, s[2] - 12, .4)], 1.2); put(b, slide(th, .16, rng), 0, .5); put(b, tap(th, rng, 1.5), .12, .9); out["seal"] = b
    out["ask"] = tune([(0, s[4], .5), (.14, s[3], .5), (.28, s[4], .6)], 1.0)
    n = int(.9 * SR); sw = band(n, 500, 7000, rng) * np.linspace(0, 1, n) ** 2.5
    b = tune([(.88, s[0] - 12, 1), (.9, s[0], .8), (.96, s[2], .7), (1.03, s[4], .7), (1.12, s[5], .6)], 2.8); put(b, sw, 0, .5); put(b, tap(th, rng, 2), .88, .8); out["reveal"] = b
    out["marriage"] = tune([(0, s[1], .6), (0, s[2], .6), (.22, s[2], .6), (.22, s[4], .6), (.44, s[4], .7), (.44, s[5], .6)], 2.2)
    out["win_hand"] = tune([(k * .11, x, .6) for k, x in enumerate(s[:5])] + [(.62, s[0], .5), (.62, s[2], .5), (.62, s[4], .7)], 2.4)
    out["lose_hand"] = tune([(0, s[2], .6), (.22, s[1] - 1, .6), (.46, s[0] - 5, .7)], 2.0)
    out["win_match"] = tune([(k * .1, x, .6) for k, x in enumerate(s + [s[4], s[5], 19, 24])] + [(1.1, x, .5) for x in (s[0] - 12, s[0], s[2], s[4], s[5])], 3.6)
    out["lose_match"] = tune([(0, s[4], .6), (.3, s[2], .6), (.6, s[1] - 1, .6), (1.0, s[0] - 12, .8), (1.0, s[2] - 12, .5)], 3.0)
    return out
LEVEL = dict(deal=.45, lift=.22, play=.75, button=.3, shuffle=.55, sweep=.55, bid=.5, ask=.55)
LEVEL["pass"] = .4
if __name__ == "__main__":
    for name in sys.argv[1:] or THEMES:
        os.makedirs(f"audio/{name}", exist_ok=True)
        for k, x in make(THEMES[name], np.random.default_rng(29)).items():
            m = min(220, len(x)); x[-m:] *= np.linspace(1, 0, m)
            x = (x / np.abs(x).max() * LEVEL.get(k, .8) * 32767).astype("<i2")
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", str(SR), "-ac", "1", "-i", "-", "-c:a", "libvorbis", "-q:a", "5", f"audio/{name}/{k}.ogg"], input=x.tobytes(), check=True)
        print(name, "ok")
