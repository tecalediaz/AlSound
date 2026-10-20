#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p Brand/generated Sources/AlSound/Resources/Brand
export CLANG_MODULE_CACHE_PATH="${ALSOUND_CLANG_CACHE:-/private/tmp/alsound-clang-cache}"
swift -module-cache-path "${ALSOUND_SWIFT_CACHE:-/private/tmp/alsound-brand-swift}" Packaging/generate-brand-assets.swift Brand/generated
cp Brand/generated/mark-negative.png Brand/generated/mark-positive.png Sources/AlSound/Resources/Brand/

python3 - <<'PY'
from pathlib import Path
import struct
import subprocess

source = Path('Brand/generated/AlSound-icon-1024.png')
iconset = Path('Brand/generated/AlSound.iconset')
iconset.mkdir(exist_ok=True)
sizes = (
    (16, 'icon_16x16.png'), (32, 'icon_16x16@2x.png'),
    (32, 'icon_32x32.png'), (64, 'icon_32x32@2x.png'),
    (128, 'icon_128x128.png'), (256, 'icon_128x128@2x.png'),
    (256, 'icon_256x256.png'), (512, 'icon_256x256@2x.png'),
    (512, 'icon_512x512.png'), (1024, 'icon_512x512@2x.png'),
)
for size, name in sizes:
    subprocess.run(['sips', '-z', str(size), str(size), str(source), '--out', str(iconset / name)], check=True, stdout=subprocess.DEVNULL)

# PNG-backed ICNS entries are understood by macOS. This avoids relying on
# iconutil, which rejects valid iconsets on some macOS tool installations.
entries = (
    ('icp4', 'icon_16x16.png'), ('icp5', 'icon_32x32.png'),
    ('icp6', 'icon_32x32@2x.png'), ('ic07', 'icon_128x128.png'),
    ('ic08', 'icon_256x256.png'), ('ic09', 'icon_512x512.png'),
    ('ic10', 'icon_512x512@2x.png'),
)
chunks = []
for kind, name in entries:
    data = (iconset / name).read_bytes()
    chunks.append(kind.encode('ascii') + struct.pack('>I', len(data) + 8) + data)
body = b''.join(chunks)
Path('Packaging/AlSound.icns').write_bytes(b'icns' + struct.pack('>I', len(body) + 8) + body)
PY
