"""Optional, explicit model download. Normal application startup is offline."""
import hashlib
from pathlib import Path
from tempfile import TemporaryDirectory

import requests

from classroom import MODEL_DIR

FILES = {
    "tokens.txt": "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc",
    "model.int8.onnx": "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51",
}


def checksum(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def install():
    MODEL_DIR.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=MODEL_DIR) as scratch:
        for name, expected in FILES.items():
            target = MODEL_DIR / name
            if target.is_file() and checksum(target) == expected:
                continue
            url = f"https://huggingface.co/csukuangfj/{MODEL_DIR.name}/resolve/main/{name}"

            temp = Path(scratch) / name
            with requests.get(url, stream=True, timeout=(15, 120)) as response:
                response.raise_for_status()
                with temp.open("wb") as output:
                    for block in response.iter_content(1024 * 1024):
                        output.write(block)
            if checksum(temp) != expected:
                raise ValueError(f"校验失败，未安装 {name}")
            temp.replace(target)
    print(MODEL_DIR)


if __name__ == "__main__":
    install()
