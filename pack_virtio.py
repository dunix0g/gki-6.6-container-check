"""Collect the installed virtio disk and PCI modules in dependency order."""
from pathlib import Path
import sys
import tarfile


def resolve(root):
    deps = {}
    for line in (root / "modules.dep").read_text().splitlines():
        module, children = line.split(":", 1)
        deps[module] = children.split()
    ordered = []
    visiting = set()

    def visit(name):
        if name in visiting:
            raise ValueError("Cyclic module dependencies")
        if name in ordered:
            return
        path = root / name
        if (not name.startswith("kernel/") or path.suffix != ".ko"
                or ".." in path.parts or path.resolve() != path or not path.is_file()):
            raise ValueError(f"Invalid module: {name}")
        visiting.add(name)
        for sub in deps[name]:
            visit(sub)
        visiting.remove(name)
        ordered.append(name)

    for target in ("virtio_pci.ko", "virtio_blk.ko"):
        match, = (m for m in deps if Path(m).name == target)
        visit(match)
    return ordered


if __name__ == "__main__":
    directory = Path(sys.argv[1]).resolve(strict=True)
    modules = resolve(directory)
    print("Virtio load order:", *modules)
    with tarfile.open(sys.argv[2], "x:gz") as archive:
        archive.add(directory / "modules.dep", arcname="modules.dep", recursive=False)
        for module in modules:
            archive.add(directory / module, arcname=module, recursive=False)
