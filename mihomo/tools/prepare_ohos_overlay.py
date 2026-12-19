"""Generate a hash-checked, OHOS-only compatibility overlay without editing the module cache."""
import argparse
import hashlib
import json
from pathlib import Path

GVISOR = 'github.com/metacubex/gvisor@v0.0.0-20260922041103-e2cbcd6e7400'
SHA256 = '02777ed32eb038951e0f5d69f91a690fdc89283d0de0c445cdf5c0de2b36794a'
OLD = '''	if err := unix.Fstat(fd, &stat); err != nil {
		return false, fmt.Errorf("unix.Fstat(%v,...) failed: %v", fd, err)
	}'''
NEW = '''	if err := unix.Fstat(fd, &stat); err != nil {
		// OHOS VPN descriptors allow I/O but may reject getattr. Probe the
		// socket API instead; ENOTSOCK identifies a valid non-socket fd.
		if err == unix.EACCES || err == unix.EPERM {
			_, socketErr := unix.GetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_TYPE)
			if socketErr == nil { return true, nil }
			if socketErr == unix.ENOTSOCK { return false, nil }
		}
		return false, fmt.Errorf("unix.Fstat(%v,...) failed: %v", fd, err)
	}'''

def prepare(module_cache: Path, output: Path) -> Path:
    source = module_cache / GVISOR / 'pkg/tcpip/link/fdbased/endpoint.go'
    raw = source.read_bytes()
    if hashlib.sha256(raw).hexdigest() != SHA256:
        raise ValueError('Pinned gVisor endpoint changed; review the OHOS overlay before building')
    text = raw.decode()
    if text.count(OLD) != 1:
        raise ValueError('gVisor socket detection patch is not unique')
    output.mkdir(parents=True, exist_ok=True)
    target = output / 'gvisor_endpoint.go'
    target.write_text(text.replace(OLD, NEW), encoding='utf-8', newline='\n')
    overlay = output / 'overlay.json'
    overlay.write_text(json.dumps({'Replace': {str(source.resolve()): str(target.resolve())}}), encoding='utf-8')
    return overlay.resolve()

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--module-cache', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    print(prepare(args.module_cache, args.output))
