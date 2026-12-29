"""Avela interface cues. Run python3 make_sounds.py OUTPUT_DIRECTORY."""
from array import array
from functools import partial
from math import cos, exp, sin, sqrt, tau
from pathlib import Path
import sys
import wave

RATE = 48000
# Duration in ms, peak in dBFS and stereo side level relative to mid in dB.
CUES = {
    'start':   (694,  -9.08, -32),
    'end':     (742,  -9.08, -36),
    'heard':   (272, -16.00, -35),
    'done':    (478, -11.00, -33),
    'ask':     (514, -10.50, -32),
    'trouble': (437, -11.50, -35),
    'note':    (225, -16.75, -33),
    'close':   (301, -17.00, -36),
}


def frames(ms):
    return round(ms * RATE / 1000)


def hz(note):
    return 440 * 2 ** ((note - 69) / 12)


def ease(x):
    return .5 - .5 * cos(.5 * tau * min(1, max(0, x)))


def drop(data, at, gain, notes, attack, hold, decay, rim, shine, phase=0):
    """One continuously pitched body. Each (ms, MIDI pitch) is local to it.

    The lip opens independently of the body, then damps faster. A very
    light, stiff flexural mode floats above both. All times are in ms.
    """
    first = frames(at)
    knots = [(frames(t), hz(note)) for t, note in notes]
    knots.append((len(data), knots[-1][1]))
    body = phase
    edge = phase * rim + .18
    glass = 0
    j = 0
    for i in range(len(data) - first):
        if i >= knots[j+1][0]:
            j += 1
        a, lo = knots[j]
        b, hi = knots[j+1]
        f = lo + (hi-lo) * ease((i-a) / (b-a))
        t = i * 1000 / RATE
        age = max(0., t - attack - hold)
        level = gain * ease(t / attack) * (.85 * exp(-age/decay)
                                          + .15 * exp(-age/(2.38*decay)))
        # The two surfaces part by a few cents, then come back into tune.
        body += tau * f / RATE
        edge += tau * f * rim * (1 + .012 * exp(-t/27)) / RATE
        glass += tau * (f * .35 + knots[-1][1] * 2.37) / RATE
        lip = shine * ease(t / (attack * .7 + 3)) * exp(-age/(2.7*decay))
        data[first+i] += level * (sin(body) + lip * sin(edge)
                                  + .033 * exp(-t/59) * sin(glass))


def score(name, x):
    bead = partial(drop, x)

    # at, level, pitch path, attack, hold, decay, lip ratio, lip level, phase
    if name == 'start':
        bead(4, 1.12, [(0, 58), (15, 60.5), (54, 61.6), (100, 63)], 11, 18, 27, 2, .038)
        bead(55, .80, [(0, 63.5), (34, 65.16), (73, 65)], 13, 4, 67, 1.5, .58, 1.95)
    elif name == 'end':
        bead(3, 1, [(0, 63), (74, 58), (104, 57.94), (140, 58)], 89, 23, 58, 2, 0)
        bead(50, .84, [(0, 70.5), (25, 70)], 10, 44, 43, 2, .042, 0.05)
    elif name == 'heard':
        bead(3, 1, [(0, 58.4), (30, 60.45), (52, 60)], 13, 7, 37, 1.5, .40)
    elif name == 'done':
        bead(3, .74, [(0, 64.4), (23, 65)], 14, 6, 36, 1.5, .28)
        bead(88, 1, [(0, 60.5), (34, 60), (83, 60.08)], 21, 13, 56, 2, .46)
    elif name == 'ask':
        bead(4, .76, [(0, 61), (47, 60)], 21, 4, 43, 2, .31)
        bead(121, 1, [(0, 63), (68, 67.3), (106, 67)], 36, 14, 53, 1.5, .38)
    elif name == 'trouble':
        bead(4, 1, [(0, 59), (57, 57)], 18, 10, 33, 2, .57)
        bead(77, .86, [(0, 56), (66, 53.3), (112, 53)], 14, 10, 50, 2, .57)
    elif name == 'note':
        bead(3, 1, [(0, 66), (21, 65)], 8, 4, 30, 1.5, .64)
    elif name == 'close':
        bead(4, 1, [(0, 62), (55, 55), (71, 54.8)], 36, 4, 33, 2, .32)


def room(dry, width):
    """Small stereo return from four recirculating delay lines."""
    n = len(dry)
    # Negative indices read the untouched, zero-filled ends during startup.
    a, b, c, d = ([0.] * n for _ in range(4))
    mid, side = [], []
    feedback = .822 / 2  # divide by two to normalize the Hadamard matrix
    for i, v in enumerate(dry):
        p, q, r, s = a[i-659], b[i-953], c[i-1531], d[i-1907]
        # Orthogonal scattering, with loss at each reflection.
        a[i] = v + feedback * (p+q+r+s)
        b[i] = v + feedback * (p-q+r-s)
        c[i] = v + feedback * (p+q-r-s)
        d[i] = v + feedback * (p-q-r+s)
        mid.append(v + .016 * (p+q+r+s))
        side.append(p-q+r-s)
    scale = 10**(width/20) * sqrt(sum(x*x for x in mid)/sum(x*x for x in side))
    left = [x + y*scale for x, y in zip(mid, side)]
    right = [x - y*scale for x, y in zip(mid, side)]
    return left, right


def render(name):
    duration, peak, width = CUES[name]
    dry = [0.] * frames(duration)
    score(name, dry)
    channels = room(dry, width)
    n = len(dry)
    fade = frames(duration * .36)
    window = [ease(i/frames(3)) * ease((n-1-i)/fade) for i in range(n)]
    weight = sum(window)
    for ch in channels:
        dc = sum(v*w for v, w in zip(ch, window)) / weight
        ch[:] = [(v-dc)*w for v, w in zip(ch, window)]
    gain = 32768 * 10**(peak/20) / max(max(map(abs,ch)) for ch in channels)
    pcm = array('h', [0]) * (n*2)
    for index, ch in enumerate(channels):
        samples = array('h', (round(gain*v) for v in ch))
        # Undo integer rounding bias at evenly spaced interior samples.
        residue = sum(samples)
        for k in range(abs(residue)):
            samples[n//5 + k*(n//2)//abs(residue)] -= 1 if residue > 0 else -1
        assert samples[0] == samples[-1] == sum(samples) == 0
        assert max(map(abs,samples)) <= 32768 * 10**(-9/20)
        pcm[index::2] = samples
    if sys.byteorder != 'little':
        pcm.byteswap()
    return pcm.tobytes()


def main(directory):
    directory.mkdir(parents=True, exist_ok=True)
    for name in CUES:
        pcm = render(name)
        with wave.open(str(directory / (name + '.wav')), 'wb') as out:
            out.setparams((2, 2, RATE, len(pcm)//4, 'NONE', 'not compressed'))
            out.writeframes(pcm)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('Usage: python3 make_sounds.py OUTPUT_DIRECTORY')
    main(Path(sys.argv[1]))
