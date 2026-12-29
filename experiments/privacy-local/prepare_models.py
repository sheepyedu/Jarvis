"""Prepare two frozen Newmean graphs from pinned public releases or local files."""

import argparse
import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parent
MANIFEST = json.loads((ROOT / "privacy_local/models.json").read_text())
FILES = {"nano": "model_q4.onnx", "large": "model_q4e.onnx"}


def asset(source, repo, filename, expected):
    if source is not None:
        data = (source / Path(filename).name).read_bytes()
    else:
        url = f"https://huggingface.co/{repo['source']}/resolve/{repo['revision']}/{filename}"
        with urlopen(url, timeout=60) as response:
            data = response.read(32 * 1024 * 1024)
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError("unexpected asset")
    return data


def prepare(source, destination):
    import onnx

    if destination.exists():
        raise FileExistsError
    destination.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=destination.parent) as tmp:
        folder = Path(tmp)
        (folder / "tokenizer.json").write_bytes(
            asset(source, MANIFEST["nano"], "tokenizer.json", MANIFEST["tokenizer"])
        )
        for key, name in FILES.items():
            spec = MANIFEST[key]
            data = asset(source, spec, "onnx/" + name, spec["original"])
            graph = onnx.load_model_from_string(data)
            # Expose the existing classifier input. All quantized weights stay frozen.
            graph.graph.output.append(
                onnx.helper.make_tensor_value_info(
                    spec["hidden"], onnx.TensorProto.FLOAT, ["b", "n", 384]
                )
            )
            data = graph.SerializeToString()
            if hashlib.sha256(data).hexdigest() != spec["sha256"]:
                raise ValueError("unexpected prepared graph")
            (folder / (key + ".onnx")).write_bytes(data)
        folder.rename(destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument(
        "--from-dir",
        type=Path,
        help="Directory containing the original model files and tokenizer",
    )
    group.add_argument(
        "--download",
        action="store_true",
        help="Fetch only the pinned public model files",
    )
    parser.add_argument("--output", type=Path, default=ROOT / "models")
    args = parser.parse_args()
    try:
        prepare(args.from_dir, args.output)
    except FileExistsError:
        parser.exit(1, "Destination exists. Use --output with a new directory.\n")
    except (OSError, ValueError, ImportError):
        parser.exit(
            1, "Cannot prepare models. Check access, pinned assets and ONNX version.\n"
        )
