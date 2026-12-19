# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Oculus Desktop Project
"""Recovery keys made of English words: as hard to guess as systemd's 256 bit letter keys, and possible to type."""
import math
import secrets

WORDLIST = "/usr/share/oculus/wordlist/eff_large_wordlist.txt"
BITS = 256


def words(path=WORDLIST):
    with open(path, encoding="ascii") as handle:
        found = [line.split()[1] for line in handle if line.strip()]
    if len(found) < 7776 or len(set(found)) != len(found) or max(map(len, found)) > 10:
        raise ValueError("%s is not the word list" % path)
    return found


def generate(path=WORDLIST, bits=BITS):
    """Words separated by single spaces, as many as it takes for `bits` of randomness (20 from this list)"""
    choices = words(path)
    count = math.ceil(bits / math.log2(len(choices)))
    return " ".join(secrets.choice(choices) for _ in range(count))
