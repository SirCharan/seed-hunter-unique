#!/usr/bin/env python3
"""
Minimal BIP39 helpers used by seed_shard.py (unique-words hunt).

Full historical async hunter lives in sister all-words repo; this file ships the
derive / entropy-index helpers the shard runner imports.

If you need the full async scanner CLI, copy from SirCharan/seed-hunter or re-run
Documents/_bootstrap_seed_hunter_unique.sh which overwrites this from the working tree.
"""

from __future__ import annotations

import hashlib
import hmac
import struct
import sys
from typing import List, Optional

try:
    from eth_account import Account
    from mnemonic import Mnemonic
except ImportError as e:
    missing = str(e).split()[-1] if "No module named" in str(e) else "required package"
    print("ERROR: Missing dependency:", missing)
    print("  pip install eth-account mnemonic")
    sys.exit(1)

try:
    import coincurve as _coincurve
    from Crypto.Hash import keccak as _keccak
    _FAST_DERIVE = True
except ImportError:
    _coincurve = None
    _keccak = None
    _FAST_DERIVE = False

Account.enable_unaudited_hdwallet_features()

MNEMO = Mnemonic("english")
DEFAULT_PATH = "m/44'/60'/0'/0/0"
ENTROPY_BITS_BY_LENGTH = {12: 128, 15: 160, 18: 192, 21: 224, 24: 256}
TEST_MNEMONIC_LIMIT = 100_000
_SECP256K1_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
_BIP44_ETH_INDICES = (44 | 0x80000000, 60 | 0x80000000, 0 | 0x80000000)


def _derive_eth_default_fast(phrase: str) -> str:
    """Fast C-accelerated BIP39+BIP32+EIP55 derivation for m/44'/60'/0'/0/0."""
    seed = hashlib.pbkdf2_hmac("sha512", phrase.encode("utf-8"), b"mnemonic", 2048, 64)
    digest = hmac.digest(b"Bitcoin seed", seed, "sha512")
    key, chain = digest[:32], digest[32:]
    for idx in _BIP44_ETH_INDICES:
        digest = hmac.digest(chain, b"\x00" + key + struct.pack(">I", idx), "sha512")
        key = ((int.from_bytes(digest[:32], "big") + int.from_bytes(key, "big")) % _SECP256K1_N).to_bytes(32, "big")
        chain = digest[32:]
    for idx in (0, 0):
        pub = _coincurve.PublicKey.from_secret(key).format(compressed=True)
        digest = hmac.digest(chain, pub + struct.pack(">I", idx), "sha512")
        key = ((int.from_bytes(digest[:32], "big") + int.from_bytes(key, "big")) % _SECP256K1_N).to_bytes(32, "big")
        chain = digest[32:]
    uncomp = _coincurve.PublicKey.from_secret(key).format(compressed=False)[1:]
    k = _keccak.new(digest_bits=256)
    k.update(uncomp)
    addr_hex = k.hexdigest()[-40:]
    kh = _keccak.new(digest_bits=256)
    kh.update(addr_hex.encode("ascii"))
    hhex = kh.hexdigest()
    return "0x" + "".join(c.upper() if int(hhex[i], 16) >= 8 else c for i, c in enumerate(addr_hex))


def derive_address_sync(phrase: str, path: str) -> Optional[str]:
    """Returns checksummed address or None."""
    try:
        if _FAST_DERIVE and path == DEFAULT_PATH:
            return _derive_eth_default_fast(phrase)
        Account.enable_unaudited_hdwallet_features()
        acct = Account.from_mnemonic(phrase, account_path=path)
        return acct.address
    except Exception:
        return None


def derive_addresses_batch_sync(phrases: List[str], path: str) -> List[Optional[str]]:
    """Derive a batch of phrases in one executor hop (releases GIL in C)."""
    if _FAST_DERIVE and path == DEFAULT_PATH:
        out: List[Optional[str]] = []
        for phrase in phrases:
            try:
                out.append(_derive_eth_default_fast(phrase))
            except Exception:
                out.append(None)
        return out
    return [derive_address_sync(p, path) for p in phrases]


def entropy_bits_for_length(length: int) -> int:
    try:
        return ENTROPY_BITS_BY_LENGTH[length]
    except KeyError as exc:
        supported = ", ".join(str(n) for n in sorted(ENTROPY_BITS_BY_LENGTH))
        raise ValueError(f"Unsupported mnemonic length {length}. Supported: {supported}") from exc


def valid_mnemonic_space(length: int, test_mode: bool) -> int:
    """Total number of valid BIP39 mnemonics to scan."""
    if test_mode:
        return TEST_MNEMONIC_LIMIT
    return 2 ** entropy_bits_for_length(length)


def entropy_index_to_phrase(idx: int, length: int) -> str:
    """Map entropy index 0..2^bits-1 to a checksum-valid BIP39 mnemonic."""
    bits = entropy_bits_for_length(length)
    if idx < 0 or idx >= (1 << bits):
        raise ValueError(f"Entropy index {idx} out of range for {length}-word mnemonics")
    entropy = idx.to_bytes(bits // 8, byteorder="big")
    return MNEMO.to_mnemonic(entropy)
