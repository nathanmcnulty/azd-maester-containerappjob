"""Inspect the Azure CLI's local ACR upload tar from a clean offline checkout."""
from pathlib import Path
import shlex
import tarfile
import tempfile

from azure.cli.command_modules.acr._archive_utils import _pack_source_code


def inspect(root):
    dockerfile = root / "Dockerfile"
    required = {"Dockerfile"}
    for line in dockerfile.read_text().splitlines():
        if not line.lstrip().upper().startswith("COPY"):
            continue
        words = shlex.split(line, comments=True)
        if words and words[0].upper() == "COPY":
            if len(words) < 3 or not words[-1].startswith("/"):
                raise ValueError("Review changed COPY syntax")
            required.update(words[1:-1])
    if "runtime-packages.lock.json" not in required or len(required) != 11:
        raise ValueError("Review changed production context")
    with tempfile.TemporaryDirectory() as work:
        path = Path(work) / "context.tar.gz"
        _pack_source_code(str(root), str(path), str(dockerfile), "Dockerfile")
        with tarfile.open(path) as archive:
            names = archive.getnames()
            review = [n for n in names if n.split("/")[:2] in
                      (["review", "packaging"], ["review", "rollback"])]
            if review:
                raise ValueError(f"Review files in upload context: {sorted(review)}")
            for name in sorted(required):
                # The CLI also appends the specified Dockerfile explicitly.
                members = [m for m in archive.getmembers() if m.name == name]
                if not members or (name != "Dockerfile" and len(members) != 1):
                    raise ValueError(f"Missing or ambiguous input: {name}")
                for member in members:
                    if not member.isfile() or archive.extractfile(member).read() != (root / name).read_bytes():
                        raise ValueError(f"Changed bytes: {name}")
                print("PASS", name)
    print("PASS no package or rollback review entries, all COPY inputs unchanged")


if __name__ == "__main__":
    inspect(Path(__file__).resolve().parents[2])
