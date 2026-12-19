#!/usr/bin/bash
# Word recovery keys: 256 bits, words of at most 10 letters, lowercase, single spaces, never the same twice.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)/rootfs"
python3 -I - "$root" <<'PY'
import math, re, sys
sys.path.insert(0, sys.argv[1] + "/usr/lib/oculus")
import recovery_words
path = sys.argv[1] + "/usr/share/oculus/wordlist/eff_large_wordlist.txt"
listed = set(recovery_words.words(path))
keys = [recovery_words.generate(path) for _ in range(200)]
assert len(set(keys)) == len(keys)
for key in keys:
    parts = key.split(" ")
    assert len(parts) == 20 and len(parts) * math.log2(len(listed)) >= 256, key
    assert all(part in listed and len(part) <= 10 for part in parts), key
    assert re.fullmatch(r"[a-z -]+", key) and len(key) < 512
PY
echo "recovery-words: ok"
