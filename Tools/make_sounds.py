"""Render Avela's dry interface sounds. Run with Python 3, no dependencies."""
from array import array
import cmath
from math import cos, exp, log10, sin, sqrt, tanh, tau
from pathlib import Path
from random import Random
import sys
import wave

HERE = Path(__file__).resolve().parent
RATE = 48000
D, E, FS, A, B = (440 * 2 ** (n / 12) for n in (-7, -5, -3, 0, 2))
LENGTHS = dict(start=308, end=257, heard=104, done=369,
               ask=407, trouble=228, note=71, close=88)

# Relative frequency, amplitude, decay (relative to body), phase in turns.
# A near-unison pair sustains the body. The lip and rim die off sooner.
MODES = (
    (1.000, 1.00, 0.76, 0.00),
    (1.006, 0.21, 0.71, 0.08),
    (2.010, 0.38, 0.65, 0.19),
    (2.670, 0.21, 0.52, 0.32),
    (2.698, 0.08, 0.47, 0.26),
    (3.008, 0.19, 1.11, 0.56),
    (3.029, 0.08, 0.96, 0.49),
    (4.213, 0.15, 0.37, 0.10),
    (5.437, 0.14, 0.56, 0.33),
    (7.341, 0.09, 0.21, 0.66),
)


def frames(ms):
    return round(RATE * ms / 1000)


def ramp(t):
    """Half-cosine from silence to unity."""
    return 0.5 - 0.5 * cos(tau * 0.5 * min(1., max(0., t)))


def bandpass(data, hz, q):
    """Constant peak gain biquad for the air at the point of contact."""
    w = tau * hz / RATE
    alpha = sin(w) / (2 * q)
    gain = alpha / (1 + alpha)
    a, b = 2 * cos(w) / (1 + alpha), (alpha - 1) / (1 + alpha)
    x1 = x2 = y1 = y2 = 0.
    for x in data:
        y = gain * (x - x2) + a * y1 + b * y2
        yield y
        x1, x2, y1, y2 = x, x1, y, y1


class Drop:
    def __init__(self, ms, seed):
        self.data = [0.] * frames(ms)
        self.rng = Random(seed)

    def ring(self, at, pitch, level, attack, decay, bend, settle, glass=1.):
        """Times in ms. Bend is the initial pitch offset in semitones."""
        start = frames(at)
        for j, (ratio, weight, life, phase) in enumerate(MODES):
            f = pitch * ratio * 2 ** (self.rng.uniform(-2.0, 2.0) / 1200)
            # Shorter strikes in the upper modes. Keep the top octave soft.
            gain = level * weight / (1 + (f / 3200) ** 4)
            if j >= 2:
                gain *= glass
            rise = max(2.5, attack * (1 if j < 2 else 0.72))
            fall = decay * life
            # The rigid rim bends less than the fluid core.
            offset = (2 ** (bend / 12) - 1) * (1 if j < 3 else .20)
            stop = min(len(self.data), start + frames(rise + 11 * fall))
            for i in range(start, stop):
                t = (i - start) * 1000 / RATE
                amp = gain * ramp(t / rise) * exp(-t / fall)
                # Integral of a frequency approaching f exponentially.
                time = t + offset * settle * (1 - exp(-t / settle))
                self.data[i] += amp * sin(tau * (f * time / 1000 + phase))

    def touch(self, at, hz, level, decay, attack=2.7, q=1.2):
        """A dry, band-limited puff. Level is its RMS before enveloping."""
        start = frames(at)
        size = min(len(self.data) - start, frames(attack + 11 * decay))
        white = (self.rng.uniform(-1, 1) for _ in range(size))
        noise = list(bandpass(bandpass(white, hz, q), hz * .89, 1.1))
        scale = level / sqrt(sum(x*x for x in noise) / size)
        for i, x in enumerate(noise):
            t = i * 1000 / RATE
            self.data[start+i] += scale * x * ramp(t / attack) * exp(-t / decay)

    def pcm(self, peak_db):
        n = len(self.data)
        fade = min(frames(26), n // 4)
        win = [ramp(i / frames(2.8)) * ramp((n-1-i) / fade) for i in range(n)]
        signal = [tanh(.42 * x) for x in self.data]
        dc = sum(x*w for x, w in zip(signal, win)) / sum(win)
        signal = [(x-dc)*w for x, w in zip(signal, win)]
        scale = 32768 * 10 ** (peak_db / 20) / max(map(abs, signal))
        result = array('h', (round(x * scale) for x in signal))
        # Cancel the integer rounding residue with spaced single-LSB changes.
        residue = sum(result)
        for k in range(abs(residue)):
            i = n//4 + k * (n//2) // abs(residue)
            result[i] -= 1 if residue > 0 else -1
        return result


def render(name):
    s = Drop(LENGTHS[name], name)
    # Ring arguments: onset, pitch, level, rise, decay, bend, settling time, glass.
    if name == 'start':
        s.touch(0, 1760, .28, 12)
        s.ring(0, D, .76, 4, 34, -1.6, 8, .94)
        s.touch(12, 1180, .25, 47, 27, 4)
        s.ring(14, A, .87, 42, 76, -1.3, 28, .56)
        s.ring(9, D*4, .25, 8, 78, -1.18, 9, .37)
    elif name == 'end':
        s.touch(0, 1710, .27, 12)
        s.ring(0, A, .79, 6, 31, 1.35, 12, .9)
        s.touch(12, 880, .20, 42, 24, 4)
        s.ring(16, D, .87, 38, 64, 1.7, 28, .55)
        s.ring(6, A*2, .25, 11, 63, .88, 11, .35)
    elif name == 'heard':
        s.touch(0, 1260, .21, 10)
        s.ring(0, E, 1, 4.4, 23, -1.5, 7, .93)
    elif name == 'done':
        s.touch(0, 1890, .29, 11)
        s.ring(0, FS, .82, 5, 36, -.81, 9, .91)
        s.ring(2, 2*FS, .32, 13, 73, -.17, 11, .6)
        s.touch(87, 1600, .17, 19, 8)
        s.ring(89, D, .58, 14, 52, -.7, 10, .86)
        s.ring(92, 2*D, .39, 24, 80, -.21, 13, .46)
    elif name == 'ask':
        s.touch(0, 1450, .29, 13)
        s.ring(0, B, .72, 7, 54, -.53, 16, .84)
        s.touch(91, 1340, .28, 54, 31, 5)
        s.ring(113, E, .38, 14, 67, -.55, 17, .52)
        s.ring(118, 2*E, .69, 38, 78, -1.65, 55, .51)
    elif name == 'trouble':
        s.touch(0, 710, .34, 25, 5)
        s.ring(0, D, .82, 8, 57, 2.3, 36, .34)
        s.touch(48, 570, .17, 25, 16)
    elif name == 'note':
        s.touch(0, 2260, .28, 5)
        s.touch(5, 1870, .19, 16, 6, 3)
        s.ring(0, 2*D, .68, 2.8, 14, -.42, 6, 1.16)
        s.ring(0, 3*A, .2, 3.8, 19, .28, 7, .43)
    elif name == 'close':
        s.touch(0, 1310, .25, 14, 12)
        s.ring(4, A, .82, 12, 15, 4, 13, .78)
    return s.pcm(-9 if name == 'ask' else -12)


def save(path, pcm):
    if sys.byteorder == 'big':
        pcm.byteswap()
    with wave.open(str(path), 'wb') as out:
        out.setparams((1, 2, RATE, len(pcm), 'NONE', 'not compressed'))
        out.writeframes(pcm.tobytes())


def fft(x):
    """Radix-2 FFT on a zero-padded whole cue."""
    if len(x) == 1:
        return x
    even, odd = fft(x[::2]), fft(x[1::2])
    step = -1j * tau / len(x)
    branch = [v * cmath.exp(step*k) for k, v in enumerate(odd)]
    return ([a+b for a,b in zip(even, branch)] +
            [a-b for a,b in zip(even, branch)])


def measure(path):
    with wave.open(str(path), 'rb') as src:
        assert (src.getnchannels(), src.getsampwidth(), src.getframerate()) == (1, 2, RATE)
        data = array('h', src.readframes(src.getnframes()))
    if sys.byteorder == 'big':
        data.byteswap()
    assert data[0] == data[-1] == sum(data) == 0
    n = len(data)
    peak = max(map(abs, data))
    rms = sqrt(sum(x*x for x in data) / n)
    size = 1 << (n - 1).bit_length()
    mag = [abs(v) for v in fft(list(data) + [0.] * (size-n))[:size//2+1]]
    freqs = [k * RATE / size for k in range(len(mag))]
    centroid = sum(f*m for f,m in zip(freqs, mag)) / sum(mag)
    power = sum(m*m for m in mag)
    band = sum(m*m for f,m in zip(freqs, mag) if 250 <= f <= 5000)
    print(f'{path.name:12} {n*1000/RATE:3.0f} ms  {20*log10(peak/32768):6.2f}  '
          f'{20*log10(rms/32768):6.2f}  {centroid:5.0f} Hz  '
          f'{100*band/power:6.2f}%  {data[0]} / {data[-1]}  sum={sum(data)}')


if __name__ == '__main__':
    print('File          Length    Peak     RMS  Centroid    Band  Edges   DC')
    for cue in LENGTHS:
        target = HERE / (cue + '.wav')
        save(target, render(cue))
        measure(target)
