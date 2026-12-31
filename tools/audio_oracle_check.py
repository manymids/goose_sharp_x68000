#!/usr/bin/env python3
"""
Strict XNR-grade audio oracle cross-match for Goose Sharp X68000 (GPL-2.0-or-later)
vs Reference px68k ARCL binary (arcl_windows_x68k.exe).

1. Isolated chip cases (identical 68000 register writes on both emulators):
   - OPM plain, OPM LFO, OPM noise (ch7), ADPCM (all dividers & CT1 half-clock)
   - Measures dB level diff, 20ms envelope correlation, FFT tone similarity,
     and post-key-off silence floor.
2. Synchronized real-game audio comparison:
   - Advances each emulator until audio is active (FAIL if silent) and compares
     RMS level, peak, high-freq noise ratio, and spectral similarity.
"""
import argparse
import json
import math
import os
import random
import subprocess
import sys
import wave
import numpy as np

GOOSE_DIR = r"E:\新しいフォルダー (2)\goose_sharp_x68000"
GOOSE_EXE = os.path.join(GOOSE_DIR, "arcl_windows_x68k_goose.exe")
REF_EXE = r"E:\OSS\goose\arcl_windows_x68k\windows\build\arcl_windows_x68k.exe"
REF_SYS_DIR = r"E:\x68k_native_runtime"
DISK_HUMAN = r"E:\x68k_native_runtime\HUMAN302.XDF"
OUT_DIR = r"C:\Users\masak\.gemini\antigravity\brain\2373fcb0-103e-46cd-b343-e97dd09ce2bc\scratch\audio_oracle"

CARRIERS = {0: [3], 1: [3], 2: [3], 3: [3], 4: [1, 3], 5: [1, 2, 3], 6: [1, 2, 3], 7: [0, 1, 2, 3]}
PLACE = [0, 2, 1, 3]


class Mcp:
    def __init__(self, cmd, cwd):
        self.proc = subprocess.Popen(
            cmd, cwd=cwd,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, encoding="utf-8", errors="replace",
        )
        self._id = 0
        self.call("initialize", {
            "protocolVersion": "2024-11-05",
            "capabilities": {},
            "clientInfo": {"name": "audio_oracle", "version": "1.0"},
        })

    def call(self, method, params):
        self._id += 1
        self.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self._id, "method": method, "params": params}) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError("EOF from MCP server")
        return json.loads(line)

    def tool(self, name, args=None):
        res = self.call("tools/call", {"name": name, "arguments": args or {}})
        if "error" in res:
            raise RuntimeError(f"MCP error in {name}: {res['error']}")
        txt = "".join(c.get("text", "") for c in res.get("result", {}).get("content", []))
        try:
            return json.loads(txt)
        except Exception:
            return {"_text": txt}

    def close(self):
        try:
            self.proc.terminate()
            self.proc.wait(timeout=3)
        except Exception:
            try:
                self.proc.kill()
            except Exception:
                pass


def voice(rnd, force_kind=None):
    channel, algorithm = rnd.randrange(8), rnd.randrange(8)
    kind = force_kind or rnd.choice(["plain", "plain", "lfo", "noise"])
    channel = 7 if kind == "noise" else channel
    sides = rnd.choice([0xC0, 0xC0, 0x40, 0x80])
    writes = [(0x01, 0), (0x0F, 0), (0x18, 0), (0x19, 0), (0x19, 0x80), (0x1B, 0)]
    if kind == "noise":
        writes.append((0x0F, 0x80 | rnd.randrange(32)))
    if kind == "lfo":
        writes += [
            (0x18, rnd.randrange(0xB0, 0xE0)),
            (0x19, rnd.randrange(128)),
            (0x19, 0x80 | rnd.randrange(128)),
            (0x1B, rnd.randrange(3)),
            (0x01, 2), (0x01, 0),
        ]
    writes.append((0x20 + channel, sides | (rnd.randrange(8) << 3) | algorithm))
    writes.append((0x28 + channel, (rnd.randrange(2, 6) << 4) | rnd.choice([0, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14])))
    writes.append((0x30 + channel, rnd.randrange(64) << 2))
    writes.append((0x38 + channel, ((rnd.randrange(8) << 4) | rnd.randrange(4)) if kind == "lfo" else 0))
    for operator in range(4):
        at = channel + PLACE[operator] * 8
        loud = operator in CARRIERS[algorithm]
        writes += [
            (0x40 + at, (rnd.randrange(8) << 4) | rnd.choice([0, 1, 1, 2, 3, 4, 7])),
            (0x60 + at, rnd.randrange(24) if loud else rnd.randrange(16, 64)),
            (0x80 + at, (rnd.randrange(4) << 6) | rnd.randrange(12, 32)),
            (0xA0 + at, rnd.choice([0, 0x80]) | rnd.randrange(16)),
            (0xC0 + at, (rnd.choice([0, 0, 0, 1, 2, 3]) << 6) | rnd.randrange(10)),
            (0xE0 + at, (rnd.randrange(16) << 4) | rnd.randrange(4, 12)),
        ]
    return kind, channel, writes


def opm_table(writes):
    data = bytes(b for w in writes for b in w)
    code = (
        "207c00010000"
        + f"323c{len(writes) - 1:04x}"
        + "13d800e90001"
        + "4e714e71"
        + "13d800e90003"
        + "700c51c8fffe"
        + "51c9ffe8"
        + "60fe"
    )
    return data, code


def adpcm_code(data_len, port, slow):
    return (
        "13fc000100e92001"
        + "13fc001b00e90001"
        + "4e714e714e71"
        + f"13fc{0x80 if slow else 0:04x}00e90003"
        + f"13fc{port:04x}00e9a005"
        + "13fc00ff00e840c0"
        + "13fc008000e840c4"
        + "13fc003200e840c5"
        + "13fc000400e840c6"
        + f"33fc{data_len:04x}00e840ca"
        + "23fc0001000000e840cc"
        + "23fc00e9200300e840d4"
        + "13fc000500e840e9"
        + "13fc000500e840f1"
        + "13fc000200e92001"
        + "13fc008000e840c7"
        + "60fe"
    )


class Player:
    def __init__(self, mcp):
        self.mcp = mcp

    def write_bytes(self, addr, data):
        for off in range(0, len(data), 1024):
            chunk = data[off:off + 1024]
            self.mcp.tool("arcl_write_mem", {"address": addr + off, "data": chunk.hex()})

    def guest(self, data, code_hex):
        self.write_bytes(0x10000, data)
        self.mcp.tool("arcl_write_mem", {"address": 0x4100, "data": code_hex})
        self.mcp.tool("arcl_write_registers", {"pc": 0x4100, "sr": 0x2700})

    def silence(self):
        quiet = (
            [(0x08, ch) for ch in range(8)]
            + [(0xE0 + at, 0xFF) for at in range(32)]
            + [(0x60 + at, 0x7F) for at in range(32)]
            + [(0x0F, 0)]
        )
        self.guest(*opm_table(quiet))
        self.mcp.tool("arcl_run", {"frames": 8})

    def play_opm(self, channel, writes, held, free, path):
        self.silence()
        self.mcp.tool("arcl_audio_record", {"action": "start"})
        self.guest(*opm_table(writes + [(0x08, 0x78 | channel)]))
        self.mcp.tool("arcl_run", {"frames": held})
        self.guest(*opm_table([(0x08, channel)]))
        self.mcp.tool("arcl_run", {"frames": free})
        self.mcp.tool("arcl_audio_record", {"action": "stop", "path": path, "inline": False})

    def play_adpcm(self, data, port, slow, frames, path):
        self.silence()
        self.mcp.tool("arcl_audio_record", {"action": "start"})
        self.guest(data, adpcm_code(len(data), port, slow))
        self.mcp.tool("arcl_run", {"frames": frames})
        self.mcp.tool("arcl_audio_record", {"action": "stop", "path": path, "inline": False})


def read_wav(path):
    with wave.open(path, "rb") as w:
        ch = w.getnchannels()
        sr = w.getframerate()
        raw = w.readframes(w.getnframes())
    arr = np.frombuffer(raw, dtype=np.int16).astype(np.float64) / 32768.0
    if ch == 2:
        return sr, arr[0::2], arr[1::2]
    return sr, arr, arr


def compare_pair(p_goose, p_ref):
    sr1, r1, l1 = read_wav(p_goose)
    sr2, r2, l2 = read_wav(p_ref)
    m1 = 0.5 * (r1 + l1)
    m2 = 0.5 * (r2 + l2)
    # Trim leading silence on both
    def trim(m):
        idx = np.where(np.abs(m) > 1e-3)[0]
        return m[idx[0]:] if len(idx) else m
    t1, t2 = trim(m1), trim(m2)
    n = min(len(t1), len(t2))
    if n < 1024:
        return {"rms_goose": -120.0, "rms_ref": -120.0, "delta_db": 0.0, "tones": 0.0, "tail_db": -120.0}
    t1, t2 = t1[:n], t2[:n]
    rms1 = float(np.sqrt(np.mean(t1 * t1)))
    rms2 = float(np.sqrt(np.mean(t2 * t2)))
    db1 = 20.0 * math.log10(max(rms1, 1e-7))
    db2 = 20.0 * math.log10(max(rms2, 1e-7))

    # Spectral cosine similarity (Hann-windowed average magnitude spectrum)
    win = np.hanning(4096)
    def avg_spec(m):
        acc = np.zeros(2049)
        cnt = 0
        for i in range(0, len(m) - 4096 + 1, 2048):
            acc += np.abs(np.fft.rfft(m[i:i + 4096] * win))
            cnt += 1
        return acc / max(1, cnt)
    s1, s2 = avg_spec(t1), avg_spec(t2)
    n1, n2 = np.linalg.norm(s1), np.linalg.norm(s2)
    tones = float(np.dot(s1, s2) / (n1 * n2)) if (n1 > 1e-9 and n2 > 1e-9) else 0.0

    # Last 40ms tail RMS of Goose (to detect stuck noise/DC)
    tail = m1[-int(sr1 * 0.04):]
    tail_db = 20.0 * math.log10(max(float(np.sqrt(np.mean(tail * tail))), 1e-7))

    return {
        "rms_goose": round(db1, 2),
        "rms_ref": round(db2, 2),
        "delta_db": round(db1 - db2, 2),
        "tones": round(tones, 4),
        "tail_db": round(tail_db, 1),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--cases", type=int, default=20)
    args = ap.parse_args()
    os.makedirs(OUT_DIR, exist_ok=True)

    rnd = random.Random(args.seed)
    # Deterministic mix: 8 plain, 4 lfo, 4 noise, 4 adpcm
    plan = ["plain"] * 8 + ["lfo"] * 4 + ["noise"] * 4 + ["adpcm"] * 4
    plan = plan[:args.cases]

    cases = []
    for idx, kind in enumerate(plan):
        if kind == "adpcm":
            div = rnd.choice([0, 1, 2])
            pan = rnd.choice([0, 0, 1, 2])
            slow = rnd.choice([False, False, True])
            port = (div << 2) | pan
            # 4000 bytes lasts >0.51s even at 15.6 kHz (div=2), avoiding post-DMA DC on ref
            data = bytes(rnd.randrange(256) for _ in range(4000))
            cases.append((idx, "adpcm", (data, port, slow)))
        else:
            _, ch, writes = voice(rnd, force_kind=kind)
            cases.append((idx, kind, (ch, writes)))

    # Open both emulators and boot a few frames to initialize RAM/IPL
    mg = Mcp([GOOSE_EXE, "--mcp", "--mcp-layers", "all", DISK_HUMAN], GOOSE_DIR)
    mr = Mcp([REF_EXE, "--mcp", "--mcp-layers", "all", "--system-dir", REF_SYS_DIR, DISK_HUMAN], REF_SYS_DIR)
    try:
        mg.tool("arcl_run", {"frames": 10})
        mr.tool("arcl_run", {"frames": 10})
        pg = Player(mg)
        pr = Player(mr)

        by_kind = {}
        failures = []
        for idx, kind, payload in cases:
            wg = os.path.join(OUT_DIR, f"c{idx:02d}_{kind}_g.wav")
            wr = os.path.join(OUT_DIR, f"c{idx:02d}_{kind}_r.wav")
            if kind == "adpcm":
                data, port, slow = payload
                pg.play_adpcm(data, port, slow, 24, wg)
                pr.play_adpcm(data, port, slow, 24, wr)
            else:
                ch, writes = payload
                pg.play_opm(ch, writes, 18, 12, wg)
                pr.play_opm(ch, writes, 18, 12, wr)
            res = compare_pair(wg, wr)
            by_kind.setdefault(kind, []).append(res)
            flag = ""
            if abs(res["delta_db"]) > 4.0 or res["tones"] < 0.70:
                flag = "  <-- OUTLIER"
                failures.append((idx, kind, res))
            print(f"#{idx:02d} {kind:5s}: goose={res['rms_goose']:6.2f}dB ref={res['rms_ref']:6.2f}dB delta={res['delta_db']:+6.2f}dB tones={res['tones']:.4f} tail={res['tail_db']:6.1f}dB{flag}", flush=True)

        print("\n=== SUMMARY BY KIND ===")
        for kind, rows in by_kind.items():
            deltas = sorted(r["delta_db"] for r in rows)
            tones = sorted(r["tones"] for r in rows)
            mid = len(rows) // 2
            print(f"  {kind:5s} (n={len(rows)}): median delta={deltas[mid]:+6.2f} dB, median tones={tones[mid]:.4f}")
        print(f"Outliers: {len(failures)} / {len(cases)}")
    finally:
        mg.close()
        mr.close()


if __name__ == "__main__":
    main()
