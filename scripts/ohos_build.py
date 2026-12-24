"""HarmonyOS native build helpers: SDK discovery and Go OHOS runtime overlay."""

import ctypes
import json
import os
from pathlib import Path
import shutil

NATIVE_COMPILER_UNIX = Path('llvm') / 'bin' / 'aarch64-unknown-linux-ohos-clang'
NATIVE_COMPILER_WIN = Path('llvm') / 'bin' / 'clang.exe'


def no_space_path(path: Path) -> str:
    """Convert Windows paths containing spaces to 8.3 short paths (or forward slashes)."""
    text = str(path)
    if os.name == 'nt':
        if ' ' in text:
            buf = ctypes.create_unicode_buffer(512)
            if ctypes.windll.kernel32.GetShortPathNameW(text, buf, len(buf)) > 0:
                text = buf.value
        # Fallback if 8.3 short names are disabled on the volume: use repo junction
        if ' ' in text:
            root = Path(__file__).resolve().parents[1]
            junction = root / 'mihomo' / '.tools' / 'ndk'
            if junction.exists():
                try:
                    rel = path.resolve().relative_to(junction.resolve())
                    text = str(junction / rel)
                except Exception:
                    pass
        text = text.replace('\\', '/')
    return text


def find_go_binary(root: Path) -> str:
    """Locate Go >= 1.24 toolchain from PATH or workspace .tools without hardcoding host paths."""
    env_go = os.environ.get('GO_BINARY')
    if env_go and Path(env_go).is_file():
        return env_go
    for rel in (
        Path('mihomo') / '.tools' / 'go-ohos-src' / 'bin' / ('go.exe' if os.name == 'nt' else 'go'),
        Path('mihomo') / '.tools' / 'go' / 'bin' / ('go.exe' if os.name == 'nt' else 'go'),
    ):
        cand = root / rel
        if cand.is_file():
            return str(cand)
    found = shutil.which('go')
    if found:
        return found
    raise SystemExit('Go toolchain not found. Install Go >= 1.24 or set GO_BINARY.')


def _sdk_candidates(root: Path) -> list[Path]:
    candidates: list[Path] = []
    for var in ('OHOS_NDK_HOME', 'OHOS_NATIVE_SDK', 'DEVECO_SDK_HOME', 'OHOS_SDK_HOME', 'OHOS_BASE_SDK_HOME'):
        val = os.environ.get(var)
        if val:
            base = Path(val).expanduser()
            candidates.append(base)
            candidates.append(base / 'default' / 'openharmony')
            candidates.append(base / 'default' / 'openharmony' / 'native')
    local_props = root / 'ohos' / 'local.properties'
    if local_props.is_file():
        for line in local_props.read_text(encoding='utf-8').splitlines():
            key, _, val = line.partition('=')
            if key.strip() in ('hwsdk.dir', 'sdk.dir') and val.strip():
                cleaned = val.strip().replace('\\\\', '\\').replace('\\:', ':')
                base = Path(cleaned).expanduser()
                candidates.append(base)
                candidates.append(base / 'default' / 'openharmony')
                candidates.append(base / 'default' / 'openharmony' / 'native')
    return candidates


def find_native_sdk(root: Path | None = None) -> Path:
    repo = root or Path(__file__).resolve().parents[1]
    compiler = NATIVE_COMPILER_WIN if os.name == 'nt' else NATIVE_COMPILER_UNIX
    for cand in _sdk_candidates(repo):
        if (cand / compiler).is_file():
            return cand
        if (cand / 'native' / compiler).is_file():
            return cand / 'native'
    raise SystemExit(
        'HarmonyOS NDK not found. Set DEVECO_SDK_HOME / OHOS_SDK_HOME or configure ohos/local.properties.'
    )


def go_overlay(root: Path, goroot: str) -> Path:
    """Generate Go runtime overlay for HarmonyOS musl c-shared:
    1. Fixed TP+8 TLS slot (GAP_ABOVE_TP) instead of initial-exec R_AARCH64_TLS_TPREL.
    2. Zeroed argv buffer in _rt0_arm64_lib (musl .init_array passes no argc/argv).
    3. HarmonyOS root CA directories in crypto/x509.
    """
    overlay_dir = root / 'build' / 'ohos-go-overlay'
    files: dict[str, str] = {}

    def write(relative: str, content: str) -> None:
        dest = overlay_dir / relative
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(content, encoding='utf-8', newline='\n')
        files[str(Path(goroot) / relative)] = str(dest)

    goroot_path = Path(goroot)
    tls_asm = (goroot_path / 'src' / 'runtime' / 'tls_arm64.s').read_text(encoding='utf-8')
    tls_asm = tls_asm.replace('LOAD_TLS_G_R0', 'MOVD\truntime·ohos_tls_g_offset(SB), R0')
    tls_asm = tls_asm.replace('runtime·tls_g', 'runtime·ohos_tls_g_offset')
    start = tls_asm.index('#ifdef TLSG_IS_VARIABLE')
    tail = tls_asm.index('GLOBL runtime·ohos_tls_g_offset+0(SB), TLSBSS, $8')
    end = tls_asm.index('\n#endif', tail) + len('\n#endif')
    if end < len(tls_asm) and tls_asm[end] == '\n':
        end += 1
    replacement = (
        '// HarmonyOS (musl/aarch64): TP+8 lies inside GAP_ABOVE_TP (16 bytes reserved).\n'
        'DATA runtime·ohos_tls_g_offset+0(SB)/8, $8\n'
        'GLOBL runtime·ohos_tls_g_offset+0(SB), NOPTR, $8\n'
    )
    tls_asm = tls_asm[:start] + replacement + tls_asm[end:]
    if 'DATA runtime·ohos_tls_g_offset+0(SB)/8, $8' not in tls_asm:
        raise SystemExit('Failed to generate HarmonyOS TLS slot overlay for tls_arm64.s')
    write('src/runtime/tls_arm64.s', tls_asm)

    asm = (goroot_path / 'src' / 'runtime' / 'asm_arm64.s').read_text(encoding='utf-8')
    if 'MOVW\tR0, 8(RSP) // argc' not in asm or 'MOVD\tR1, 16(RSP) // argv' not in asm:
        raise SystemExit('Go src/runtime/asm_arm64.s missing expected rt0_go argc/argv lines')
    asm = asm.replace(
        'MOVW\tR0, 8(RSP) // argc',
        'MOVW\tZR, 8(RSP) // argc (musl passes no args to init_array)',
        1,
    ).replace(
        'MOVD\tR1, 16(RSP) // argv',
        'MOVD\t$runtime·ohos_empty_argv(SB), R1 // zeroed argv buffer for auxv fallback\n\tMOVD\tR1, 16(RSP)',
        1,
    )
    if 'GLOBL _rt0_arm64_lib_argv<>(SB),NOPTR, $8' in asm:
        asm = asm.replace(
            'GLOBL _rt0_arm64_lib_argv<>(SB),NOPTR, $8',
            'GLOBL _rt0_arm64_lib_argv<>(SB),NOPTR, $8\nGLOBL runtime·ohos_empty_argv+0(SB), NOPTR, $24',
            1,
        )
    if 'GLOBL runtime·ohos_empty_argv' not in asm:
        asm = asm.rstrip() + '\nGLOBL runtime·ohos_empty_argv+0(SB), NOPTR, $24\n'
    write('src/runtime/asm_arm64.s', asm)

    write('src/crypto/x509/zz_ohos_roots.go', '''package x509

func init() {
\tcertDirectories = append(certDirectories,
\t\t"/system/etc/security/cacerts",
\t\t"/data/misc/keychain/certs-added",
\t\t"/data/service/el1/public/security/cacerts",
\t)
\tcertFiles = append(certFiles,
\t\t"/system/etc/ssl/certs/cacert.pem",
\t\t"/etc/ssl/certs/cacert.pem",
\t)
}
''')

    manifest = overlay_dir / 'overlay.json'
    manifest.write_text(json.dumps({'Replace': files}, indent=2) + '\n', encoding='utf-8')
    return manifest
