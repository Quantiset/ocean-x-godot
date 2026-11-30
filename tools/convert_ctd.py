# /// script
# dependencies = ["pyproj"]
# ///
"""Convert processed SSM profile CSVs to strict, deterministic Godot JSON."""

import argparse
import csv
import hashlib
import json
import math
from pathlib import Path

from pyproj import Transformer

ROOT = Path(__file__).resolve().parents[1]
TRANSFORMER = Transformer.from_crs(4326, 32653, always_xy=True)
METADATA = ("Date", "Time", "Latitude", "Longitude")
COLUMNS = ("depth", "sound speed", "salinity", "temperature")


def number(text, path, row, name, optional=False):
    text = text.strip()
    if not text and optional:
        return None
    try:
        value = float(text)
    except ValueError as exc:
        raise ValueError(f"{path.name}:{row}: invalid {name}: {text!r}") from exc
    if not math.isfinite(value):
        raise ValueError(f"{path.name}:{row}: non-finite {name}: {text!r}")
    return value


def read_profile(path):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        rows = csv.reader(stream, skipinitialspace=True)
        metadata = {}
        for line, name in enumerate(METADATA, 1):
            row = next(rows, [])
            if len(row) != 2 or row[0].strip() != name or not row[1].strip():
                raise ValueError(f"{path.name}:{line}: expected {name} and a value")
            metadata[name] = row[1].strip()
        lat = number(metadata["Latitude"], path, 3, "latitude")
        lon = number(metadata["Longitude"], path, 4, "longitude")
        if not -90 <= lat <= 90 or not -180 <= lon <= 180:
            raise ValueError(f"{path.name}:3-4: coordinates out of range")
        header = next(rows, [])
        if tuple(x.strip().lower() for x in header) != COLUMNS:
            raise ValueError(f"{path.name}:5: expected columns {', '.join(COLUMNS)}")
        samples = []
        for row in rows:
            line = rows.line_num
            if len(row) != len(COLUMNS):
                raise ValueError(f"{path.name}:{line}: expected {len(COLUMNS)} columns")
            depth = number(row[0], path, line, "depth")
            if depth < 0:
                raise ValueError(f"{path.name}:{line}: negative depth")
            number(row[1], path, line, "sound speed", optional=True)
            salinity = number(row[2], path, line, "salinity", optional=True)
            temperature = number(row[3], path, line, "temperature", optional=True)
            samples.append([depth, temperature, salinity])
    if not samples:
        raise ValueError(f"{path.name}: no profile samples")
    samples.sort(key=lambda sample: sample[0])
    easting, northing = TRANSFORMER.transform(lon, lat, errcheck=True)
    source_type = next((part.upper() for part in path.stem.split("_")
                        if part.upper() in {"AML", "CTD", "RBR", "XBT", "WOA23"}), "Unknown")
    return {
        "id": path.name,
        "filenames": [path.name],
        "source_type": source_type,
        "date": metadata["Date"],
        "time": metadata["Time"],
        "latitude": lat,
        "longitude": lon,
        "easting": easting,
        "northing": northing,
        "samples": samples,
    }


def convert(source):
    paths = sorted(source.glob("*.csv"), key=lambda path: path.name)
    if not paths:
        raise ValueError(f"{source}: no CSV profiles found")
    profiles = []
    seen = {}
    for path in paths:
        contents = path.read_bytes()
        digest = hashlib.sha256(contents).digest()
        # Compare bytes as well as hashes so only exact duplicates are collapsed.
        match = next((p for data, p in seen.get(digest, []) if data == contents), None)
        if match is not None:
            match["filenames"].append(path.name)
        else:
            profile = read_profile(path)
            profiles.append(profile)
            seen.setdefault(digest, []).append((contents, profile))
    return {"schema_version": 1, "crs": "EPSG:32653", "profiles": profiles}, len(paths)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", nargs="?", type=Path, default=ROOT / "data" / "CTD")
    parser.add_argument("--output", type=Path, default=ROOT / "data" / "ctd_profiles.json")
    args = parser.parse_args()
    try:
        data, count = convert(args.source)
        text = json.dumps(data, ensure_ascii=True, allow_nan=False, separators=(",", ":")) + "\n"
        args.output.write_text(text, encoding="utf-8", newline="\n")
    except (OSError, ValueError, csv.Error) as exc:
        parser.exit(1, f"CTD conversion failed: {exc}\n")
    print(f"{count} inputs, {count - len(data['profiles'])} duplicates, "
          f"{len(data['profiles'])} profiles -> {args.output}")


if __name__ == "__main__":
    main()
