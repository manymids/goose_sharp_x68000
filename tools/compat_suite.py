#!/usr/bin/env python3
"""
Compatibility verification suite for Goose Sharp X68000 (GPLv2 clean-room build)
vs Reference px68k ARCL binary (arcl_windows_x68k.exe).

Covers:
  1. Real software screen & gameplay comparison (HUMAN302, SION II, CH68K,
     Salamander, Space Harrier, Final Fight, XDOOM)
  2. OPM FM + ADPCM audio comparison (RMS dB, peak, FFT spectrum correlation)
  3. 68040 FPU (SoftFloat clean-room) & X68030 SCSI boot verification
  4. State save/load determinism (arcl_save_state / arcl_load_state) & test_core
"""
import argparse
import json
import math
import os
import subprocess
import sys
import time
import wave
import numpy as np
from PIL import Image

GOOSE_DIR = r"E:\新しいフォルダー (2)\goose_sharp_x68000"
GOOSE_EXE = os.path.join(GOOSE_DIR, "arcl_windows_x68k_goose.exe")
REF_EXE = r"E:\OSS\goose\arcl_windows_x68k\windows\build\arcl_windows_x68k.exe"
REF_SYS_DIR = r"E:\x68k_native_runtime"
OUT_DIR = r"C:\Users\masak\.gemini\antigravity\brain\2373fcb0-103e-46cd-b343-e97dd09ce2bc\scratch\compat"

DISKS = {
    "human302": r"E:\x68k_native_runtime\HUMAN302.XDF",
    "sion2": r"E:\x68k_native_runtime\OH10_5.XDF",
    "ch68": r"E:\x68k_native_runtime\CH68_101.2HD",
    "salamander": r"E:\android_x68k\app\src\main\assets\Salamander.hdm",
    "harrier": r"E:\android_x68k\app\src\main\assets\Space Harrier.hdm",
    "ff": r"E:\android_x68k\app\src\main\assets\Final Fight.hdf",
    "xdoom": os.path.join(GOOSE_DIR, "XDOOM.HDF"),
    "scsi": os.path.join(GOOSE_DIR, "SCSI_HDD.HDS"),
}


class McpClient:
    def __init__(self, cmd, cwd):
        self.cmd = cmd
        self.proc = subprocess.Popen(
            cmd, cwd=cwd,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, encoding="utf-8", errors="replace",
        )
        self._id = 0
        self.call("initialize", {
            "protocolVersion": "2024-11-05",
            "capabilities": {},
            "clientInfo": {"name": "compat_suite", "version": "1.0"},
        })

    def call(self, method, params):
        self._id += 1
        req = json.dumps({"jsonrpc": "2.0", "id": self._id, "method": method, "params": params}) + "\n"
        self.proc.stdin.write(req)
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError(f"EOF from MCP server: {self.cmd}")
        return json.loads(line)

    def tool(self, name, args=None):
        res = self.call("tools/call", {"name": name, "arguments": args or {}})
        if "error" in res:
            return {"_error": res["error"]}
        content = res.get("result", {}).get("content", [])
        txt = "".join(c.get("text", "") for c in content)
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


def open_goose(disk, extra=None):
    cmd = [GOOSE_EXE, "--mcp", "--mcp-layers", "all"] + (extra or [])
    if disk:
        cmd.append(disk)
    return McpClient(cmd, GOOSE_DIR)


def open_ref(disk):
    cmd = [REF_EXE, "--mcp", "--system-dir", REF_SYS_DIR]
    if disk:
        cmd.append(disk)
    return McpClient(cmd, REF_SYS_DIR)


def compare_pngs(p1, p2):
    if not (os.path.exists(p1) and os.path.exists(p2)):
        return {"error": "missing png"}
    im1 = Image.open(p1).convert("RGB")
    im2 = Image.open(p2).convert("RGB")
    w1, h1 = im1.size
    w2, h2 = im2.size
    a1 = np.asarray(im1, dtype=np.int16)
    a2 = np.asarray(im2, dtype=np.int16)
    same_size = (w1 == w2 and h1 == h2)
    if not same_size:
        im2_r = im2.resize((w1, h1), Image.NEAREST)
        a2 = np.asarray(im2_r, dtype=np.int16)
    diff = np.abs(a1 - a2)
    diff_px = int(np.any(diff > 0, axis=2).sum())
    total_px = w1 * h1
    mae = float(diff.mean())
    non_black_1 = int(np.any(a1 > 0, axis=2).sum())
    non_black_2 = int(np.any(a2 > 0, axis=2).sum())
    return {
        "size_goose": f"{w1}x{h1}",
        "size_ref": f"{w2}x{h2}",
        "same_size": same_size,
        "diff_px": diff_px,
        "total_px": total_px,
        "match_pct": round(100.0 * (total_px - diff_px) / max(1, total_px), 2),
        "mae": round(mae, 2),
        "non_black_goose": non_black_1,
        "non_black_ref": non_black_2,
    }


def analyze_wav(path):
    if not os.path.exists(path):
        return None
    with wave.open(path, "rb") as w:
        ch = w.getnchannels()
        sr = w.getframerate()
        n = w.getnframes()
        raw = w.readframes(n)
    arr = np.frombuffer(raw, dtype=np.int16).astype(np.float64) / 32768.0
    if ch == 2 and len(arr) >= 2:
        mono = 0.5 * (arr[0::2] + arr[1::2])
    else:
        mono = arr
    if len(mono) == 0:
        return {"sr": sr, "frames": 0, "rms_db": -120.0, "peak": 0.0, "mono": mono}
    rms = float(np.sqrt(np.mean(mono * mono)))
    peak = float(np.max(np.abs(mono)))
    rms_db = 20.0 * math.log10(max(rms, 1e-7))
    return {"sr": sr, "frames": n, "rms_db": round(rms_db, 2), "peak": round(peak, 4), "mono": mono}


def compare_wavs(p1, p2):
    a1 = analyze_wav(p1)
    a2 = analyze_wav(p2)
    if not a1 or not a2:
        return {"error": "missing wav"}
    # Spectral cosine similarity across 128 log-spaced frequency bins (50 Hz .. 12000 Hz)
    def spec(m, sr):
        if len(m) < 2048:
            return np.zeros(64)
        # Average power spectrum over 4096-sample Hann windows
        win = np.hanning(4096)
        step = 2048
        acc = np.zeros(2049)
        cnt = 0
        for i in range(0, len(m) - 4096 + 1, step):
            seg = m[i:i + 4096] * win
            acc += np.abs(np.fft.rfft(seg))
            cnt += 1
        if cnt == 0:
            return np.zeros(64)
        acc /= cnt
        freqs = np.fft.rfftfreq(4096, 1.0 / sr)
        edges = np.geomspace(50.0, min(12000.0, sr * 0.45), 65)
        bins = np.zeros(64)
        for b in range(64):
            mask = (freqs >= edges[b]) & (freqs < edges[b + 1])
            if np.any(mask):
                bins[b] = acc[mask].mean()
        return bins

    s1 = spec(a1["mono"], a1["sr"])
    s2 = spec(a2["mono"], a2["sr"])
    n1, n2 = np.linalg.norm(s1), np.linalg.norm(s2)
    cos = float(np.dot(s1, s2) / (n1 * n2)) if (n1 > 1e-9 and n2 > 1e-9) else 0.0
    return {
        "goose_rms_db": a1["rms_db"],
        "ref_rms_db": a2["rms_db"],
        "delta_db": round(a1["rms_db"] - a2["rms_db"], 2),
        "goose_peak": a1["peak"],
        "ref_peak": a2["peak"],
        "spec_cosine": round(cos, 4),
        "goose_frames": a1["frames"],
        "ref_frames": a2["frames"],
    }


def run_scenario(client, tag, name, steps, record_audio_frames=0):
    """Execute a list of steps on an MCP client and capture PNGs and optional WAV."""
    shots = {}
    wav_path = None
    for idx, st in enumerate(steps):
        kind = st[0]
        if kind == "run":
            client.tool("arcl_run", {"frames": st[1]})
        elif kind == "cmd":
            client.tool("arcl_command", {"command": st[1]})
        elif kind == "joy":
            # ("joy", button, action)
            client.tool("arcl_joypad", {"port": 1, "button": st[1], "action": st[2]})
        elif kind == "key":
            client.tool("arcl_key", {"key": st[1], "action": st[2]})
        elif kind == "shot":
            label = st[1]
            p = os.path.join(OUT_DIR, f"{name}_{tag}_{label}.png")
            client.tool("arcl_screenshot", {"path": p, "inline": False})
            shots[label] = p
        elif kind == "audio":
            frames = st[1]
            wav_path = os.path.join(OUT_DIR, f"{name}_{tag}.wav")
            client.tool("arcl_audio_record", {"action": "start"})
            client.tool("arcl_run", {"frames": frames})
            client.tool("arcl_audio_record", {"action": "stop", "path": wav_path, "inline": False})
    con = client.tool("arcl_console_read", {})
    return shots, wav_path, con.get("text", "")


def run_part12(selected=None):
    os.makedirs(OUT_DIR, exist_ok=True)
    # Scenarios tuned for both Goose and Reference (px68k)
    scenarios = {
        "human302": {
            "disk": DISKS["human302"],
            "goose": [("run", 1200), ("cmd", "DIR"), ("cmd", "DIR"), ("shot", "dir_scroll")],
            "ref":   [("run", 1200), ("cmd", "DIR"), ("cmd", "DIR"), ("shot", "dir_scroll")],
        },
        "salamander": {
            "disk": DISKS["salamander"],
            "goose": [("run", 1800), ("shot", "title"), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 240), ("audio", 180), ("shot", "play")],
            "ref":   [("run", 1800), ("shot", "title"), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 240), ("audio", 180), ("shot", "play")],
        },
        "harrier": {
            "disk": DISKS["harrier"],
            "goose": [("run", 1800), ("shot", "title"), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 300), ("audio", 180), ("shot", "play")],
            "ref":   [("run", 1800), ("shot", "title"), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 300), ("audio", 180), ("shot", "play")],
        },
        "sion2": {
            "disk": DISKS["sion2"],
            "goose": [("run", 1800), ("shot", "intro"), ("run", 2400), ("shot", "title"), ("joy", "a", "press"), ("run", 15), ("joy", "a", "release"), ("run", 180), ("audio", 180), ("shot", "play")],
            "ref":   [("run", 2400), ("shot", "intro"), ("run", 2400), ("shot", "title"), ("joy", "a", "press"), ("run", 15), ("joy", "a", "release"), ("run", 180), ("audio", 180), ("shot", "play")],
        },
        "ch68": {
            "disk": DISKS["ch68"],
            "goose": [("run", 2600), ("shot", "demo"), ("joy", "b", "press"), ("run", 10), ("joy", "b", "release"), ("run", 60), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 180), ("audio", 180), ("shot", "play")],
            "ref":   [("run", 2600), ("shot", "demo"), ("joy", "b", "press"), ("run", 10), ("joy", "b", "release"), ("run", 60), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 180), ("audio", 180), ("shot", "play")],
        },
        "ff": {
            "disk": DISKS["ff"],
            "goose": [("run", 1800), ("shot", "title"), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 120), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 240), ("audio", 180), ("shot", "play")],
            "ref":   [("run", 1800), ("shot", "title"), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 120), ("joy", "a", "press"), ("run", 10), ("joy", "a", "release"), ("run", 240), ("audio", 180), ("shot", "play")],
        },
    }

    results = {}
    for name, sc in scenarios.items():
        if selected and name not in selected:
            continue
        t0 = time.time()
        print(f"--- Running {name} ---", flush=True)
        cg = open_goose(sc["disk"])
        try:
            g_shots, g_wav, g_con = run_scenario(cg, "goose", name, sc["goose"])
        finally:
            cg.close()

        cr = open_ref(sc["disk"])
        try:
            r_shots, r_wav, r_con = run_scenario(cr, "ref", name, sc["ref"])
        finally:
            cr.close()

        img_cmp = {}
        for label in g_shots:
            if label in r_shots:
                img_cmp[label] = compare_pngs(g_shots[label], r_shots[label])
        aud_cmp = compare_wavs(g_wav, r_wav) if (g_wav and r_wav) else None
        results[name] = {
            "elapsed_s": round(time.time() - t0, 1),
            "images": img_cmp,
            "audio": aud_cmp,
        }
        print(json.dumps({name: results[name]}, ensure_ascii=False), flush=True)
    return results


def run_part34():
    os.makedirs(OUT_DIR, exist_ok=True)
    res = {}

    # 3a. XDOOM.HDF (SASI HDD) on Goose
    print("--- Running xdoom (SASI HDD) ---", flush=True)
    cg = open_goose(DISKS["xdoom"])
    try:
        cg.tool("arcl_run", {"frames": 1800})
        p = os.path.join(OUT_DIR, "xdoom_goose.png")
        cg.tool("arcl_screenshot", {"path": p, "inline": False})
        con = cg.tool("arcl_console_read", {}).get("text", "")
        res["xdoom"] = {"png_bytes": os.path.getsize(p), "has_doom": "DOOM" in con}
    finally:
        cg.close()

    # 3b. HUMAN302.XDF --cpu 68040 + FPU FLOAT test
    print("--- Running human302 --cpu 68040 ---", flush=True)
    cg = open_goose(DISKS["human302"], ["--cpu", "68040"])
    try:
        cg.tool("arcl_run", {"frames": 1200})
        cg.tool("arcl_command", {"command": "DIR"})
        p = os.path.join(OUT_DIR, "human302_040_goose.png")
        cg.tool("arcl_screenshot", {"path": p, "inline": False})
        con = cg.tool("arcl_console_read", {}).get("text", "")
        res["human302_040"] = {"png_bytes": os.path.getsize(p), "has_prompt": "A>" in con}
    finally:
        cg.close()

    # 3c. SCSI_HDD.HDS --cpu 68030 and --cpu 68040
    for cpu in ["68030", "68040"]:
        print(f"--- Running SCSI_HDD.HDS --cpu {cpu} ---", flush=True)
        cg = open_goose(DISKS["scsi"], ["--cpu", cpu])
        try:
            cg.tool("arcl_run", {"frames": 1200})
            p = os.path.join(OUT_DIR, f"scsi_{cpu}_goose.png")
            cg.tool("arcl_screenshot", {"path": p, "inline": False})
            con = cg.tool("arcl_console_read", {}).get("text", "")
            im = Image.open(p).convert("RGB")
            non_black = int(np.any(np.asarray(im) > 0, axis=2).sum())
            res[f"scsi_{cpu}"] = {"png_bytes": os.path.getsize(p), "non_black_px": non_black, "console_tail": con.strip()[-200:]}
        finally:
            cg.close()

    # 4. State save/load determinism on Space Harrier & CH68K
    for name, boot_f in [("harrier", 1800), ("ch68", 2600)]:
        print(f"--- Running save/load determinism on {name} ---", flush=True)
        cg = open_goose(DISKS[name])
        try:
            cg.tool("arcl_run", {"frames": boot_f})
            state_path = os.path.join(OUT_DIR, f"state_{name}.x68s")
            cg.tool("arcl_save_state", {"slot": 1, "path": state_path})
            # Path A: advance 120f + record audio + screenshot
            wav_a = os.path.join(OUT_DIR, f"state_{name}_a.wav")
            png_a = os.path.join(OUT_DIR, f"state_{name}_a.png")
            cg.tool("arcl_audio_record", {"action": "start"})
            cg.tool("arcl_run", {"frames": 120})
            cg.tool("arcl_audio_record", {"action": "stop", "path": wav_a, "inline": False})
            cg.tool("arcl_screenshot", {"path": png_a, "inline": False})
            # Reload state and advance 120f again
            cg.tool("arcl_load_state", {"slot": 1, "path": state_path})
            wav_b = os.path.join(OUT_DIR, f"state_{name}_b.wav")
            png_b = os.path.join(OUT_DIR, f"state_{name}_b.png")
            cg.tool("arcl_audio_record", {"action": "start"})
            cg.tool("arcl_run", {"frames": 120})
            cg.tool("arcl_audio_record", {"action": "stop", "path": wav_b, "inline": False})
            cg.tool("arcl_screenshot", {"path": png_b, "inline": False})
            img_c = compare_pngs(png_a, png_b)
            aud_c = compare_wavs(wav_a, wav_b)
            res[f"state_{name}"] = {"state_bytes": os.path.getsize(state_path), "image": img_c, "audio": aud_c}
        finally:
            cg.close()

    print(json.dumps(res, ensure_ascii=False, indent=2), flush=True)
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--part", choices=["12", "34", "all"], default="all")
    ap.add_argument("--games", nargs="*")
    args = ap.parse_args()
    out = {}
    if args.part in ("12", "all"):
        out["part12"] = run_part12(args.games)
    if args.part in ("34", "all"):
        out["part34"] = run_part34()
    summary_path = os.path.join(OUT_DIR, f"summary_{args.part}.json")
    with open(summary_path, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
    print(f"Saved summary to {summary_path}")


if __name__ == "__main__":
    main()
