#!/usr/bin/env python3
"""same_behavior.py <vsrel_diagrams> <model.gltf> <program.vsrel> [count]: check that a vsrel program behaves as the
KHR_interactivity graph a glTF model carries. Both runs start, then select the same random sequence of the model's
selectable nodes (KHR_node_selectability), count sequences of 1 to 14 selections (default 100, seeded, so every run
checks the same ones), each 0.02 to 1 s after the one before, so some come while an earlier selection's delays run. Each run ends with the glTF properties it wrote, which vsrel_diagrams lists in the drawing's
text alternative; the program reads the model's own properties (--model). The runs must end with the same values
for every property the program writes, the model's graph leaving one alone counting as the model's own value; a
program may do less than the model's graph, not something else. Exits 1 on the first sequence where they differ.
"""
import json
import random
import re
import subprocess
import sys
import tempfile
from pathlib import Path


def written(tool, args):
    with tempfile.TemporaryDirectory() as folder:
        out = Path(folder) / "run.lot"
        subprocess.run([tool, *args, str(out)], check=True, capture_output=True)
        text = json.loads(out.read_text(encoding="utf-8"))["meta"]["d"]
    return dict(re.findall(r"(/(?:nodes|materials)/[^ ]+) = (\([^)]*\)|[^,.]+)", text))


def model_value(document, path):
    """A glTF property's value in the model, written as vsrel_diagrams writes values; the glTF default (a scale of
    ones, otherwise zeros) when the model leaves it out."""
    at = document
    for key in path.strip("/").split("/"):
        at = at[int(key)] if isinstance(at, list) and key.isdigit() and int(key) < len(at) else at.get(key) if isinstance(at, dict) else None
        if at is None:
            break
    if at is None:
        size = 2 if "KHR_texture_transform" in path else 3
        at = [1.0 if path.endswith("/scale") else 0.0] * size
    values = at if isinstance(at, list) else [at]

    def number(x):
        return str(int(x)) if float(x) == int(x) else f"{float(x):g}"

    return "(" + ", ".join(number(x) for x in values) + ")" if len(values) > 1 else number(values[0])


def main():
    if len(sys.argv) not in (4, 5):
        sys.exit("usage: same_behavior.py <vsrel_diagrams> <model.gltf> <program.vsrel> [count]")
    tool, model, program = sys.argv[1:4]
    count = int(sys.argv[4]) if len(sys.argv) == 5 else 100
    document = json.loads(Path(model).read_text(encoding="utf-8"))
    nodes = document["nodes"]
    selectable = [i for i, n in enumerate(nodes)
                  if n.get("extensions", {}).get("KHR_node_selectability", {}).get("selectable")]
    if not selectable:
        sys.exit(f"same_behavior.py: {model} has no selectable nodes")
    rng = random.Random(7)
    for k in range(count):
        # Each selection comes 0.02 to 1 s after the one before, so some come while an earlier one's delays run.
        at = 0.0
        times = []
        for _ in range(rng.randint(1, 14)):
            at += rng.choice((0.02, 0.05, 0.08, 0.3, 1.0))
            times.append(f"{rng.choice(selectable)}@{at:.2f}")
        picks = ",".join(times)
        theirs = written(tool, ["--select", picks, model])
        ours = written(tool, ["--model", model, "--select", picks, program])
        # What the program writes, against how the model's graph leaves the same properties (as the model has them, when
        # the model's graph does not write one).
        if not ours:
            sys.exit(f"same_behavior.py: selecting {picks}, the program writes nothing")
        theirs = {path: theirs.get(path, model_value(document, path)) for path in ours}
        if theirs != ours:
            for path in sorted(theirs):
                if theirs.get(path) != ours.get(path):
                    print(f"{path}: the model's graph {theirs.get(path)}, the program {ours.get(path)}", file=sys.stderr)
            sys.exit(f"same_behavior.py: selecting {picks} ends differently")
    print(f"{program} behaves as {model} on {count} sequences of selections of its {len(selectable)} selectable nodes",
          file=sys.stderr)


if __name__ == "__main__":
    main()
