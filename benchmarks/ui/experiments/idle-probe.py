import ctypes
import json
import os
from pathlib import Path
import resource
import selectors
import statistics
import struct
import subprocess
import sys
import time

root = Path(sys.argv[1])
rounds = 3
warmup_s = 2
sample_s = 3
names = ('mygo', 'gpui', 'naxui', 'naxui-idle-experiment')
usage_api = ctypes.CDLL('/usr/lib/libSystem.B.dylib').proc_pid_rusage
usage_api.argtypes = [ctypes.c_int32, ctypes.c_int, ctypes.c_void_p]
usage_api.restype = ctypes.c_int32


def usage(pid):
    buf = ctypes.create_string_buffer(512)
    if usage_api(pid, 4, buf):
        raise OSError(f'proc_pid_rusage failed for {pid}')
    cpu = sum(struct.unpack_from('=QQ', buf, 16))
    footprint = struct.unpack_from('=Q', buf, 72)[0]
    return cpu, footprint


def self_cpu():
    ru = resource.getrusage(resource.RUSAGE_SELF)
    return ru.ru_utime + ru.ru_stime


ours = os.getpid()
begin_cpu, begin_ticks = self_cpu(), usage(ours)[0]
stop = time.monotonic() + 0.25
while time.monotonic() < stop:
    pass
scale = (self_cpu() - begin_cpu) / (usage(ours)[0] - begin_ticks)


def measure(name):
    path = root / 'bin' / name
    with subprocess.Popen([path, 'counter', '-_NS_4445425547', 'NO'],
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as app:
        try:
            with selectors.DefaultSelector() as sel:
                sel.register(app.stdout, selectors.EVENT_READ)
                data = b''
                end = time.monotonic() + 10
                while b'\nready\n' not in b'\n' + data:
                    if not sel.select(max(0, end - time.monotonic())):
                        raise TimeoutError(f'{name}: no ready marker')
                    chunk = os.read(app.stdout.fileno(), 4096)
                    if not chunk:
                        raise RuntimeError(f'{name} exited: {data.decode(errors="replace")}')
                    data += chunk
            time.sleep(warmup_s)
            before = usage(app.pid)[0]
            start = time.monotonic()
            time.sleep(sample_s)
            after, footprint = usage(app.pid)
            elapsed = time.monotonic() - start
            return dict(cpuMsPerSec=(after - before) * scale * 1000 / elapsed,
                        physicalBytes=footprint)
        finally:
            app.kill()


samples = {name: [] for name in names}
for round_index in range(rounds):
    order = names[round_index:] + names[:round_index]
    for name in order:
        row = measure(name)
        samples[name].append(row)
        print(f'{round_index + 1} {name} {row}', file=sys.stderr, flush=True)
print(json.dumps(dict(rounds=rounds, warmupSeconds=warmup_s, measuredSeconds=sample_s,
                      samples=samples,
                      median={name: {metric: statistics.median(row[metric] for row in rows)
                                     for metric in rows[0]} for name, rows in samples.items()}), indent=2))
