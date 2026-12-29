"""Restore the pinned model and Apple libraries from the v2.0.1 release."""
from argparse import ArgumentParser
import hashlib
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory, NamedTemporaryFile
from zipfile import ZipFile

CLIENTS = Path(__file__).resolve().parents[1] / "clients"
ARCHIVE = "Jingshi-Apple-M4-2.0.1.zip"
SHA256 = "fc58815fef88bb49087388d783c141061d9580a6f213c8972fd13eb6634e22f0"


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def pending_assets():
    missing = {}
    for line in (CLIENTS / "ASSETS.sha256").read_text("utf-8").splitlines():
        expected, name = line.split("  ", 1)
        target = CLIENTS / name
        if not target.resolve().is_relative_to(CLIENTS.resolve()) or target.is_symlink():
            raise SystemExit(f"Unsafe asset path: {name}")
        if not target.exists():
            missing[name] = expected
        elif digest(target) != expected:
            raise SystemExit(f"Local file differs, please back it up and move it first: {target}")
    return missing


def restore(archive, missing):
    if digest(archive) != SHA256:
        raise SystemExit(f"Unexpected SHA-256 for {archive}. Use the v2.0.1 Apple ZIP.")
    with ZipFile(archive) as package:
        for name, expected in missing.items():
            target = CLIENTS / name
            target.parent.mkdir(parents=True, exist_ok=True)
            with NamedTemporaryFile(dir=target.parent, delete=False) as out:
                tmp = Path(out.name)
            try:
                with package.open("精拾-Apple-M4/" + name) as source, tmp.open("wb") as out:
                    shutil.copyfileobj(source, out)
                if digest(tmp) != expected:
                    raise SystemExit(f"Checksum mismatch for {name}")
                tmp.chmod(0o755 if target.suffix == ".dylib" or target.name == "onnxruntime" else 0o644)
                if target.exists() or target.is_symlink():
                    raise SystemExit(f"Refusing to overwrite {target}")
                tmp.rename(target)
            finally:
                tmp.unlink(missing_ok=True)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, nargs="?", help="Path to the v2.0.1 Apple ZIP")
    args = parser.parse_args()
    missing = pending_assets()
    if missing:
        with TemporaryDirectory() as folder:
            archive = args.archive or CLIENTS.parent / "发布/Apple/精拾-Apple-M4-2.0.1.zip"
            if not args.archive and not archive.is_file():
                if not shutil.which("gh"):
                    raise SystemExit(f"Sign in to GitHub CLI or pass a local copy of {ARCHIVE}.")
                subprocess.run(["gh", "release", "download", "v2.0.1", "-R",
                                "misaka15135/Jingshi", "-p", ARCHIVE, "-D", folder], check=True)
                archive = Path(folder) / ARCHIVE
            restore(archive, missing)
        if pending_assets():
            raise SystemExit("Incomplete asset restore")
    print(f"All assets verified. Restored {len(missing)} files.")


if __name__ == "__main__":
    main()
