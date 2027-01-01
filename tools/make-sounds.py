#!/usr/bin/env python3
"""Synthesise the Wild OS sound theme (ringtones, notification and alarm
sounds, and the small system sounds) into
packages/wild-shell/data/sounds/wildos/stereo as 48 kHz WAV.

The names are the ones Settings offers (the "Settings: every menu" board).
Run it again after changing a sound and commit the files it writes:

    python3 tools/make-sounds.py

Needs numpy.
"""

import os
import wave

import numpy as np

RATE = 48000
OUT = os.path.join(os.path.dirname(__file__), "..", "packages", "wild-shell", "data", "sounds", "wildos", "stereo")


def note(name):
    """Frequency of a note such as "C5" or "F#4"."""
    names = {"C": -9, "C#": -8, "D": -7, "D#": -6, "E": -5, "F": -4, "F#": -3, "G": -2, "G#": -1, "A": 0, "A#": 1, "B": 2}
    return 440.0 * 2 ** ((names[name[:-1]] + 12 * (int(name[-1]) - 4)) / 12)


def silence(seconds):
    return np.zeros(int(RATE * seconds))


def struck(freq, seconds, partials, attack=0.002):
    """A struck tone: each partial (ratio, level, decay seconds) dies away on
    its own, after a short attack so it does not click."""
    t = np.arange(int(RATE * seconds)) / RATE
    out = np.zeros_like(t)
    for ratio, level, decay in partials:
        if freq * ratio > RATE / 2.2:
            continue
        out += level * np.sin(2 * np.pi * freq * ratio * t) * np.exp(-t / decay)
    out *= np.minimum(1, t / attack)
    return out


def marimba(freq, seconds=0.9):
    return struck(freq, seconds, [(1, 1.0, 0.32), (4, 0.22, 0.05), (10, 0.06, 0.015)])


def bell(freq, seconds=2.2):
    return struck(freq, seconds, [(1, 1.0, 0.9), (2.0, 0.45, 0.55), (2.76, 0.3, 0.4), (5.4, 0.12, 0.18), (8.93, 0.05, 0.08)], 0.001)


def glass(freq, seconds=1.6):
    return struck(freq, seconds, [(1, 1.0, 0.6), (2.32, 0.35, 0.3), (4.25, 0.12, 0.12), (6.63, 0.05, 0.06)], 0.001)


def soft(freq, seconds, attack=0.01, release=0.12):
    """A rounded synth tone: a sine and a little second harmonic."""
    t = np.arange(int(RATE * seconds)) / RATE
    tone = np.sin(2 * np.pi * freq * t) + 0.18 * np.sin(4 * np.pi * freq * t)
    env = np.minimum(1, t / attack) * np.minimum(1, (seconds - t) / release)
    return tone * np.clip(env, 0, 1)


def glide(f0, f1, seconds, decay):
    t = np.arange(int(RATE * seconds)) / RATE
    freq = f0 * (f1 / f0) ** (t / seconds)
    phase = 2 * np.pi * np.cumsum(freq) / RATE
    return np.sin(phase) * np.exp(-t / decay) * np.minimum(1, t / 0.002)


def sequence(events, length):
    """Lay (start seconds, sound) pairs into one buffer."""
    out = np.zeros(int(RATE * length))
    for start, sound in events:
        i = int(RATE * start)
        n = min(len(sound), len(out) - i)
        out[i:i + n] += sound[:n]
    return out


def lowpass(x, cutoff):
    """One-pole low-pass, to take the edge off noise."""
    a = np.exp(-2 * np.pi * cutoff / RATE)
    y = np.zeros_like(x)
    acc = 0.0
    for i, v in enumerate(x):
        acc = (1 - a) * v + a * acc
        y[i] = acc
    return y


def write(name, x, peak=0.7):
    x = x / max(1e-9, np.max(np.abs(x))) * peak
    # A few milliseconds of fade at the end so a cut never clicks.
    fade = min(len(x), int(RATE * 0.004))
    x[-fade:] *= np.linspace(1, 0, fade)
    data = (np.clip(x, -1, 1) * 32767).astype("<i2")
    os.makedirs(OUT, exist_ok=True)
    with wave.open(os.path.join(OUT, name + ".wav"), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(data.tobytes())


def ringtones():
    beat = 0.22
    tide = ["E5", "G5", "C6", "G5", "E5", "G5", "D6", "C6", None, "E5", "G5", "C6", "B5", "G5", "E5", None]
    write("wildos-ring-tide", sequence([(i * beat, marimba(note(n))) for i, n in enumerate(tide) if n], len(tide) * beat + 0.6))

    write("wildos-ring-glass", sequence([(0.0, glass(note("A5"))), (0.36, glass(note("E6"))), (0.72, glass(note("C#6"))),
                                         (1.6, glass(note("A5"))), (1.96, glass(note("E6"))), (2.32, glass(note("F#6")))], 3.8))

    pulse = []
    for bar in range(4):
        t0 = bar * 0.8
        pulse += [(t0, soft(note("F5"), 0.11)), (t0 + 0.16, soft(note("F5"), 0.11)), (t0 + 0.4, soft(note("C6"), 0.16))]
    write("wildos-ring-pulse", sequence(pulse, 3.4))

    run = ["C5", "D5", "E5", "G5", "A5", "C6", "D6", "E6", "D6", "C6", "A5", "G5"]
    write("wildos-ring-orbit", sequence([(i * 0.18, marimba(note(n), 0.8)) for i, n in enumerate(run)], len(run) * 0.18 + 0.8))


def notifications():
    drop = glide(1500, 640, 0.14, 0.05)
    write("wildos-notify-drop", sequence([(0, drop), (0.11, 0.35 * glide(1900, 900, 0.1, 0.035))], 0.4))
    write("wildos-notify-chime", sequence([(0, bell(note("E6"), 0.9)), (0.12, bell(note("A6"), 1.1))], 1.25))
    pop = glide(420, 950, 0.05, 0.018)
    write("wildos-notify-pop", sequence([(0, pop)], 0.12))


def alarms():
    pattern = ["C5", "E5", "G5", "E5", "C6", "G5", "E5", "G5"]
    events = []
    for rep in range(3):
        level = 0.45 + 0.27 * rep
        events += [(rep * 1.6 + i * 0.2, level * marimba(note(n))) for i, n in enumerate(pattern)]
    write("wildos-alarm-rise", sequence(events, 5.4))

    bells = []
    for rep in range(3):
        t0 = rep * 1.4
        bells += [(t0, bell(note("G5"))), (t0 + 0.3, bell(note("D6"))), (t0 + 0.6, bell(note("B5")))]
    write("wildos-alarm-bells", sequence(bells, 5.4))

    t = np.arange(int(RATE * 5.0)) / RATE
    pad = sum(np.sin(2 * np.pi * note(n) * t) for n in ("C4", "G4", "E5")) / 3
    swell = np.minimum(1, t / 2.5) * np.minimum(1, (5.0 - t) / 0.6)
    arp = sequence([(1.0 + i * 0.5, 0.6 * glass(note(n), 1.2)) for i, n in enumerate(["G5", "C6", "E6", "G6", "E6", "C6", "D6"])], 5.0)
    write("wildos-alarm-dawn", 0.55 * pad * swell + arp)


def system():
    write("wildos-charging", sequence([(0, soft(note("G5"), 0.12, 0.004, 0.06)), (0.1, soft(note("D6"), 0.2, 0.004, 0.14))], 0.32), 0.5)
    rng = np.random.default_rng(7)
    click = lowpass(rng.standard_normal(int(RATE * 0.012)), 3200) * np.exp(-np.arange(int(RATE * 0.012)) / (RATE * 0.003))
    thump = glide(190, 120, 0.06, 0.018)
    write("wildos-lock", sequence([(0, 0.6 * click), (0, thump)], 0.08), 0.45)
    tick = lowpass(rng.standard_normal(int(RATE * 0.02)), 5000) * np.exp(-np.arange(int(RATE * 0.02)) / (RATE * 0.002))
    write("wildos-key", tick, 0.35)


if __name__ == "__main__":
    ringtones()
    notifications()
    alarms()
    system()
    print("written to", os.path.normpath(OUT))
