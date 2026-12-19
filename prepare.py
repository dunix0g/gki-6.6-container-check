"""Read only published AOSP GKI inputs, with mandatory integrity checks."""
from pathlib import Path
import gzip
import hashlib
import re
import sys
import zipfile


def check(condition, message):
    if not condition:
        raise ValueError(message)


def base_config(archive):
    with zipfile.ZipFile(archive) as package, package.open("boot-6.6.img") as f:
        header = f.read(4096)
        check(header[:8] == b"ANDROID!", "Unexpected header")
        length = int.from_bytes(header[8:12], "little")
        check(length == 36731392, "Unexpected kernel size")
        kernel = f.read(length)
    check(hashlib.sha256(kernel).hexdigest() ==
          "55d1056dd3d11e8cb5ab069a6ccb041731a5d03daadcca6d611fe1f8b3952b05",
          "GKI reference mismatch")
    config = gzip.decompress(kernel[kernel.index(b"IKCFG_ST")+8:kernel.index(b"IKCFG_ED")])
    check(hashlib.sha256(config).hexdigest() ==
          "032ff35b6657c91047c93090a1884993ca622d0720fc2bb772a7ef0558c3fb7e",
          "Unexpected embedded configuration")
    return config


def kmi_list(src):
    bazel = (src / "BUILD.bazel").read_text()
    names = set(re.findall(r'"android/(abi_gki_aarch64_\w+)"', bazel))
    check(len(names) == 32 and "abi_gki_aarch64_qcom" in names, "Review GKI list selection")
    symbols = set()
    for name in sorted(names | {"abi_gki_aarch64"}):
        for row in (src / "android" / name).read_text().splitlines():
            symbol = row.partition("#")[0].strip()
            if not symbol or symbol == "[abi_symbol_list]":
                continue
            check(re.fullmatch(r"\w+", symbol), f"Unexpected entry in {name}: {symbol}")
            symbols.add(symbol)
    check(len(symbols) > 3500 and "module_layout" in symbols, "Incomplete KMI list")
    return "".join(symbol + "\n" for symbol in sorted(symbols))


if __name__ == "__main__":
    out = Path(sys.argv[1])
    (out / ".config").write_bytes(base_config("google.zip"))
    (out / "abi_symbollist.raw").write_text(kmi_list(Path("common")))
