"""What was heard, half a second at a time: how much of the old soundtrack, how much of the new one? python heard.py folder"""
import sys, numpy as np
d = sys.argv[1]; h, o, n = (np.fromfile(f"{d}/{x}.f32", dtype=np.float32)[::6] for x in ("heard", "old", "new"))
rate, w = 8000, 4000; bad = 0; was = None
def like(x, y):
    N = 1 << int(np.ceil(np.log2(len(y) + len(x)))); c = np.fft.irfft(np.fft.rfft(y, N) * np.conj(np.fft.rfft(x, N)), N)[:len(y) - len(x)]
    e = np.concatenate([[0], np.cumsum(y.astype(np.float64) ** 2)]); e = e[len(x):len(x) + len(c)] - e[:len(c)]
    return float(np.max(np.abs(c) / np.sqrt(np.maximum(e, 1e-3) * np.sum(x ** 2))))
for k in range(0, len(h) - w, w):
    x = h[k:k + w]
    if np.sqrt(np.mean(x ** 2)) < 1e-4: s = "silent"
    else:
        a, b = like(x, o), like(x, n); s = "both" if a > .4 and b > .4 else "old" if a > b else "new"; bad += s == "both"
        s += f"  (old {a:.2f}, new {b:.2f})"
    print(f"{k / rate:5.1f} s  {s}")
print("pieces with two soundtracks:", bad)
