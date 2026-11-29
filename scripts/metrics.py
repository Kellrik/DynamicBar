#!/usr/bin/env python3
"""Publish one physical-Mac sample per second, for the active Dashboard."""
import argparse
from collections import deque
import ctypes
import fcntl
import json
import os
from pathlib import Path
import selectors
import signal
import subprocess
import time

import psutil


ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUTPUT = ROOT / "cache" / "metrics.json"
MACMON = Path("/opt/homebrew/bin/macmon")
PERIOD = 1.0


def pressure_level():
    """Read the Darwin memory pressure level directly, independent of RAM usage."""
    try:
        libc = ctypes.CDLL(None, use_errno=True)
        sysctl = libc.sysctlbyname
        sysctl.argtypes = [ctypes.c_char_p, ctypes.c_void_p,
                           ctypes.POINTER(ctypes.c_size_t), ctypes.c_void_p, ctypes.c_size_t]
        value = ctypes.c_int()
        size = ctypes.c_size_t(ctypes.sizeof(value))
        if sysctl(b"kern.memorystatus_vm_pressure_level", ctypes.byref(value),
                  ctypes.byref(size), None, 0) == 0:
            return {1: "normal", 2: "warning", 4: "critical"}.get(value.value)
    except (AttributeError, OSError):
        pass
    return None


def used_memory():
    # Same accounting basis as Activity Monitor: wired + active anonymous
    # and inactive anonymous + compressed resident pages, less purgeable.
    try:
        output = subprocess.check_output(
            ["/usr/bin/vm_stat"], text=True, timeout=0.5)
        first, *rows = output.splitlines()
        page_size = int(first.split("page size of ", 1)[1].split()[0])
        pages = {name: int(value.strip().rstrip("."))
                 for name, value in (row.split(":", 1) for row in rows)}
        return max(0, page_size * (pages["Anonymous pages"] + pages["Pages wired down"]
                                  + pages["Pages occupied by compressor"] - pages["Pages purgeable"]))
    except (OSError, subprocess.SubprocessError, ValueError, IndexError, KeyError):
        return None


def network_totals():
    # Exclude loopback and virtual tunnels to avoid counting VPN traffic twice.
    return {name: (item.bytes_recv, item.bytes_sent)
            for name, item in psutil.net_io_counters(pernic=True, nowrap=False).items()
            if name.startswith("en") and name[2:].isdigit()}


def rates(previous, current, seconds):
    common = previous.keys() & current.keys()
    if not common or not 0 < seconds < 5:
        return None, None
    return tuple(sum(max(0, current[name][i] - previous[name][i]) for name in common)
                 / seconds for i in (0, 1))


class Thermal:
    def __init__(self, enabled):
        self.enabled = enabled
        self.process = None
        self.selector = selectors.DefaultSelector()
        self.buffer = b""
        self.retry = 0.0
        self.value = None
        self.gpu_value = None
        self.timestamp = 0.0

    def sample(self, now):
        if not self.enabled:
            return None
        if self.process and self.process.poll() is not None:
            self.close()
        if self.process is None and now >= self.retry:
            self.retry = now + 15
            try:
                self.process = subprocess.Popen(
                    [MACMON, "pipe", "-i", "1000"],
                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
                self.selector.register(self.process.stdout, selectors.EVENT_READ)
            except OSError:
                pass
        for key, _ in self.selector.select(0):
            self.buffer += key.fileobj.read1(65536)
            while b"\n" in self.buffer:
                line, self.buffer = self.buffer.split(b"\n", 1)
                try:
                    temps = json.loads(line)["temp"]
                    value = float(temps["cpu_temp_avg"])
                    gpu = temps.get("gpu_temp_avg")
                    self.gpu_value = float(gpu) if isinstance(gpu, (float, int)) and 0 < gpu < 150 else None
                    if 0 < value < 150:
                        self.value, self.timestamp = value, now
                except (KeyError, ValueError, TypeError):
                    continue
        return self.value if now - self.timestamp <= 4 else None

    def close(self):
        process, self.process = self.process, None
        if process is not None:
            self.selector.unregister(process.stdout)
            process.stdout.close()
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
        self.buffer = b""
        self.value = None
        self.gpu_value = None
        self.timestamp = 0


def run(output, samples, thermal_enabled):
    stop = False

    def stop_requested(*_):
        nonlocal stop
        stop = True

    signal.signal(signal.SIGTERM, stop_requested)
    signal.signal(signal.SIGINT, stop_requested)
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_suffix(".tmp")
    thermal = Thermal(thermal_enabled)
    cpu_history, thermal_history = deque(maxlen=60), deque(maxlen=60)
    previous = network_totals()
    last = time.monotonic()
    psutil.cpu_percent(interval=None)
    psutil.cpu_percent(interval=None, percpu=True)
    count = 0
    parent_pid = os.getppid()
    try:
        while not stop and (samples == 0 or count < samples):
            time.sleep(max(0, last + PERIOD - time.monotonic()))
            if stop or (samples == 0 and os.getppid() != parent_pid):
                break
            now = time.monotonic()
            current = network_totals()
            down, up = rates(previous, current, now - last)
            cpu_history.append(psutil.cpu_percent(interval=None))
            thermal_history.append(thermal.sample(now))
            sample = {
                "timestamp": time.time(), "cpu": cpu_history[-1],
                "cpu_history": list(cpu_history), "used": used_memory(),
                "total": psutil.virtual_memory().total, "pressure": pressure_level(),
                "down": down, "up": up, "thermal": thermal_history[-1],
                "thermal_history": list(thermal_history),
                "cores": psutil.cpu_percent(interval=None, percpu=True),
                "swap_used": psutil.swap_memory().used,
                "available": psutil.virtual_memory().available,
                "interfaces": sorted(current.keys()),
                "gpu_thermal": thermal.gpu_value if now - thermal.timestamp <= 4 else None,
            }
            temporary.write_text(json.dumps(sample, allow_nan=False))
            temporary.replace(output)
            previous, last = current, now
            count += 1
    finally:
        thermal.close()
        thermal.selector.close()
        temporary.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--samples", type=int, default=0)
    parser.add_argument("--no-thermal", action="store_true")
    args = parser.parse_args()
    if args.samples < 0:
        parser.error("--samples must be nonnegative")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.with_suffix(".lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Another collector owns this output")
        run(args.output, args.samples, not args.no_thermal)
