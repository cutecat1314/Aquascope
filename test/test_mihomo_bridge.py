"""Exercise the real host c-shared adapter, including lifecycle and controller."""
import ctypes
import json
from pathlib import Path
import socket
import sys
import subprocess
import tempfile
import time
import urllib.error
import urllib.request


def exercise(work):
    bridge = ctypes.CDLL(str(Path(sys.argv[1]).resolve()))
    bridge.mihomo_init.argtypes = [ctypes.c_char_p]
    bridge.mihomo_start.argtypes = [ctypes.c_char_p, ctypes.c_int]
    bridge.mihomo_last_error.restype = ctypes.c_void_p
    bridge.mihomo_free_string.argtypes = [ctypes.c_void_p]

    def check(code):
        if code == 0:
            return
        ptr = bridge.mihomo_last_error()
        try:
            raise AssertionError(ctypes.string_at(ptr).decode())
        finally:
            bridge.mihomo_free_string(ptr)

    if work:
        home = Path(work) / 'private' / 'kernel'
        check(bridge.mihomo_init(str(home).encode()))
        assert (home / 'config.yaml').is_file(), 'init must place config inside its private home'
        with socket.socket() as port_probe:
            port_probe.bind(('127.0.0.1', 0))
            port = port_probe.getsockname()[1]
        payload = f'''mixed-port: 0
external-controller: 127.0.0.1:{port}
secret: bridge-test-only
mode: direct
log-level: silent
ipv6: false
dns:
  enable: false
tun:
  enable: false
rules:
  - MATCH,DIRECT
'''.encode()
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        for cycle in range(3):
            check(bridge.mihomo_start(payload, len(payload)))
            assert bridge.mihomo_is_running() == 1
            deadline = time.monotonic() + 5
            while True:
                try:
                    request = urllib.request.Request(f'http://127.0.0.1:{port}/version',
                        headers={'Authorization': 'Bearer bridge-test-only'})
                    with opener.open(request, timeout=1) as response:
                        assert json.load(response)['meta'] is True
                    break
                except (urllib.error.URLError, OSError):
                    if time.monotonic() >= deadline:
                        raise
                    time.sleep(.02)
            try:
                opener.open(f'http://127.0.0.1:{port}/version', timeout=1)
                raise AssertionError('anonymous controller request succeeded')
            except urllib.error.HTTPError as error:
                assert error.code == 401
            check(bridge.mihomo_stop())
            assert bridge.mihomo_is_running() == 0
            deadline = time.monotonic() + 5
            while True:
                try:
                    connection = socket.create_connection(('127.0.0.1', port), timeout=.2)
                except OSError:
                    break
                connection.close()
                assert time.monotonic() < deadline, 'controller listener leaked after stop'
                time.sleep(.02)
            print(f'BRIDGE_CYCLE_OK {cycle + 1}')
        check(bridge.mihomo_stop())
        # A live controller must not hide a failed TUN. On Windows a supplied
        # fd is rejected before any adapter or routes can be created.
        broken = payload.replace(b'  enable: false\nrules:',
            b'  enable: true\n  stack: gvisor\n  file-descriptor: 999999\nrules:')
        code = bridge.mihomo_start(broken, len(broken))
        assert code != 0, 'failed TUN was reported as ready'
        assert bridge.mihomo_is_running() == 0, 'failed TUN left the kernel running'
        ptr = bridge.mihomo_last_error()
        try:
            assert b'TUN' in ctypes.string_at(ptr), 'TUN failure detail was lost'
        finally:
            bridge.mihomo_free_string(ptr)
        print('BRIDGE_TUN_FAILURE_ROLLBACK_OK')


if __name__ == '__main__':
    if len(sys.argv) > 2:
        exercise(sys.argv[2])
    else:
        # The Go runtime keeps cache.db open for the life of the loaded DLL.
        # End its process before removing the isolated test home on Windows.
        with tempfile.TemporaryDirectory(prefix='mihomo-abi-') as work:
            subprocess.run([sys.executable, __file__, sys.argv[1], work], check=True)
        print('MIHOMO_BRIDGE_HOST_OK')
