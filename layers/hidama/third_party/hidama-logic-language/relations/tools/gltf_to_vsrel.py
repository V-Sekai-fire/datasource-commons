#!/usr/bin/env python3
"""gltf_to_vsrel.py <model.gltf> <out.vsrel>: a glTF model's KHR_interactivity graph (its default graph) as a vsrel
program, the reverse of vsrel_to_json. Each event is a handler (variables are declared in on start, custom events
are on name(value type, ...) handlers); each flow is a statement (variable/set, pointer/set, event/send as a call of the event, flow/branch,
flow/sequence, flow/setDelay, debug/log); each value is a call of the operation by its name (the standard
library, std/interactivity.vsrel, in the specification's input order) or a variable, an event's output, a
pointer read or an inline value. A value operation that more than one socket reads is a let, so the program has one node for it as the graph does. A pointer
template parameter given as a literal is written into the pointer. Exits 1 with the reason for what has no vsrel
form.
"""
import json
import re
import sys
from decimal import Decimal
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
TABLE = re.findall(r"^operation ([a-z]+/[A-Za-z0-9]+)\(([^)]*)\)$", (HERE / "std" / "interactivity.vsrel").read_text(encoding="utf-8"), re.M)
SOCKETS = {op: [s.strip() for s in sockets.split(",") if s.strip()] for op, sockets in TABLE}
SHORT = {}
for op in SOCKETS:
    SHORT.setdefault(op.split("/")[1], []).append(op)
VECTORS = ("float2", "float3", "float4", "float2x2", "float3x3", "float4x4")


def fail(why):
    sys.exit(f"gltf_to_vsrel.py: {why}")


def number(x, signature):
    """A number as vsrel writes it: plain decimal digits (no exponent), a float with a point, a minus sign before it."""
    if signature == "int":
        return str(int(x))
    if x != x or x in (float("inf"), float("-inf")):
        fail(f"no vsrel form for the float {x}")
    text = format(Decimal(repr(float(x))), "f")
    return text if "." in text else text + ".0"


class Converter:
    def __init__(self, graph):
        self.g = graph
        self.nodes = graph["nodes"]
        self.decls = graph["declarations"]
        self.types = [t["signature"] for t in graph.get("types", [])]
        self.vars = graph.get("variables", [])
        self.events = graph.get("events", [])
        self.var_names = [self.name(v.get("name") or v.get("id") or f"v{k}", f"v{k}") for k, v in enumerate(self.vars)]
        self.event_names = [self.name(e.get("id") or e.get("name") or f"e{k}", f"e{k}") for k, e in enumerate(self.events)]
        self.lines = []
        # how many value sockets read each node, and which handler each flow node belongs to
        self.readers = {}
        for n in self.nodes:
            for v in n.get("values", {}).values():
                if "node" in v:
                    self.readers[v["node"]] = self.readers.get(v["node"], 0) + 1
        self.lets = {}  # node -> name, for shared pure nodes
        self.owner = {}  # flow node -> its entry

    @staticmethod
    def name(text, fallback):
        n = re.sub(r"[^A-Za-z0-9_]", "_", str(text))
        return n if re.match(r"[A-Za-z_]", n) else fallback

    def op(self, i):
        return self.decls[self.nodes[i]["declaration"]]["op"]

    def config(self, i, key):
        c = self.nodes[i].get("configuration", {}).get(key)
        return c["value"] if c else None

    def literal(self, v):
        sig = self.types[v["type"]] if "type" in v and v["type"] < len(self.types) else None
        vals = v.get("value", [])
        if sig == "bool":
            return "true" if vals[0] else "false"
        if sig in ("int", "float"):
            return number(vals[0], sig)
        if sig in VECTORS:
            return f"{sig}({', '.join(number(x, 'float') for x in vals)})"
        if sig == "ref":
            return f"ref {json.dumps(vals[0])}"
        fail(f"no vsrel form for an inline value of type {sig}")

    # Handlers in scope: entry node -> names of its outputs.
    def entry_outputs(self, i):
        op = self.op(i)
        if op == "event/receive":
            return list(self.events[self.config(i, "event")[0]].get("values", {}).keys())
        if op == "event/onSelect":
            return ["selectedNode", "controllerIndex", "selectionPoint", "selectionRayOrigin", "event"]
        if op == "event/onTick":
            return ["timeSinceStart", "timeSinceLastTick"]
        return []

    def depends_on_entry(self, i, seen=None):
        """Whether value node i reads an event's output (so it belongs inside that handler)."""
        seen = seen if seen is not None else set()
        if i in seen:
            return False
        seen.add(i)
        if self.op(i).startswith("event/") or self.op(i).startswith("flow/"):
            return True
        return any(self.depends_on_entry(v["node"], seen) for v in self.nodes[i].get("values", {}).values() if "node" in v)

    def source(self, v):
        """The vsrel text of a value socket's source."""
        if "node" not in v:
            return self.literal(v)
        i, socket = v["node"], v.get("socket", "value")
        op = self.op(i)
        if op.startswith("event/") or op.startswith("flow/"):
            if socket not in self.entry_outputs(i):
                fail(f"node {i} ({op}) output {socket} has no vsrel name")
            return socket
        text = self.lets.get(i) or self.value(i)
        return text if socket == "value" else f"{text}.{socket}"

    def value(self, i):
        op = self.op(i)
        vals = self.nodes[i].get("values", {})
        if op == "variable/get":
            return self.var_names[self.config(i, "variable")[0]]
        if op == "pointer/get":
            return f"pointer {self.types[self.config(i, 'type')[0]]} {json.dumps(self.pointer(i))}"
        if op == "math/switch":
            args = [f"selection: {self.source(vals['selection'])}", f"default: {self.source(vals['default'])}"]
            args += [f"{c}: {self.source(vals[str(c)])}" for c in self.config(i, "cases")]
            return f"math/switch({', '.join(args)})"
        if op not in SOCKETS:
            fail(f"node {i}: {op} has no vsrel form")
        name = op.split("/")[1] if len(SHORT[op.split("/")[1]]) == 1 else op
        order = SOCKETS[op]
        if list(vals.keys()) == order[: len(vals)] and set(vals) <= set(order):
            args = [self.source(vals[s]) for s in order if s in vals]
        else:
            args = [f"{s}: {self.source(vals[s])}" for s in vals]
        return f"{name}({', '.join(args)})"

    def pointer(self, i):
        path = self.config(i, "pointer")[0]
        vals = self.nodes[i].get("values", {})

        def fill(m):
            v = vals.get(m.group(2))
            if v is None or "node" in v:
                fail(f"node {i}: pointer parameter {m.group(2)} is not a literal")
            x = v["value"][0]
            return x.rsplit("/", 1)[1] if isinstance(x, str) else str(int(x))

        return re.sub(r"(\[|\{)([^\]\}]+)(\]|\})", fill, path)

    def emit(self, depth, text):
        self.lines.append("  " * depth + text)

    def flows(self, i, depth, first_prefix=None):
        """The statements from flow node i on, at depth; the first line may start with '| '."""
        prefix = first_prefix
        while i is not None:
            op, n = self.op(i), self.nodes[i]
            vals, out = n.get("values", {}), n.get("flows", {})

            def line(text):
                nonlocal prefix
                if prefix:
                    self.emit(depth - 1, prefix + text)
                    prefix = None
                else:
                    self.emit(depth, text)

            if op == "variable/set":
                for k in self.config(i, "variables"):
                    line(f"{self.var_names[k]} := {self.source(vals[str(k)])}")
                i = out.get("out", {}).get("node")
            elif op == "pointer/set":
                line(f"pointer {self.types[self.config(i, 'type')[0]]} {json.dumps(self.pointer(i))} := {self.source(vals['value'])}")
                i = out.get("out", {}).get("node")
            elif op == "event/send":
                e = self.config(i, "event")[0]
                keys = list(self.events[e].get("values", {}).keys())
                args = ", ".join(self.source(vals[k]) for k in keys)
                line(f"{self.event_names[e]}({args})")
                i = out.get("out", {}).get("node")
            elif op == "flow/setDelay":
                if "out" in out or "node" in vals.get("duration", {}):
                    fail(f"node {i}: a delay is written as delay seconds, with only its done flow")
                line(f"delay {number(vals['duration']['value'][0], 'float')}")
                i = out.get("done", {}).get("node")
            elif op == "debug/log":
                line(f"log({json.dumps(self.config(i, 'message')[0])})")
                i = out.get("out", {}).get("node")
            elif op == "flow/branch":
                line(f"branch {self.source(vals['condition'])}")
                if "true" not in out:
                    fail(f"node {i}: a branch with only a false flow has no vsrel form")
                self.flows(out["true"]["node"], depth + 1, "| ")
                if "false" in out:
                    self.flows(out["false"]["node"], depth + 1, "| ")
                return
            elif op == "flow/sequence":
                line("sequence")
                for k in sorted(out, key=lambda s: [ord(c) for c in s]):  # ASCII ids: UTF-16 order
                    self.flows(out[k]["node"], depth + 1, "| ")
                return
            else:
                fail(f"node {i}: {op} has no vsrel statement")

    def convert(self):
        # Shared value operations: a top-level let when they read no event's output.
        for i, count in sorted(self.readers.items()):
            op = self.op(i)
            if count > 1 and not op.startswith(("event/", "flow/")) and not self.depends_on_entry(i):
                self.lets[i] = f"n{i}"
        for i in sorted(self.lets):
            name = self.lets.pop(i)
            self.emit(0, f"let {name} = {self.value(i)}")
            self.lets[i] = name
        if self.lets:
            self.emit(0, "")
        entries = [i for i in range(len(self.nodes)) if self.op(i) in ("event/onStart", "event/onSelect", "event/receive", "event/onTick")]
        starts = [i for i in entries if self.op(i) == "event/onStart"]
        if len(starts) > 1:
            fail("more than one event/onStart")
        if self.vars or starts:
            self.emit(0, "on start:")
            for k, v in enumerate(self.vars):
                sig = self.types[v["type"]]
                if sig not in ("int", "float", "bool"):
                    fail(f"variable {self.var_names[k]} of type {sig} has no vsrel declaration")
                self.emit(1, f"var {self.var_names[k]} = {self.literal({'type': v['type'], 'value': v.get('value', [0])})}")
            if starts and "out" in self.nodes[starts[0]].get("flows", {}):
                self.flows(self.nodes[starts[0]]["flows"]["out"]["node"], 1)
            self.emit(0, "")
        for i in entries:
            op = self.op(i)
            if op == "event/onStart":
                continue
            if op == "event/onSelect":
                self.emit(0, f"on select {self.config(i, 'nodeIndex')[0]}:")
            elif op == "event/onTick":
                self.emit(0, "on tick:")
            else:
                e = self.config(i, "event")[0]
                params = ", ".join(f"{k} {self.types[t['type']]}" for k, t in self.events[e].get("values", {}).items())
                self.emit(0, f"on {self.event_names[e]}" + (f"({params}):" if params else ":"))
            if "out" in self.nodes[i].get("flows", {}):
                self.flows(self.nodes[i]["flows"]["out"]["node"], 1)
            self.emit(0, "")
        return "\n".join(self.lines).rstrip() + "\n"


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: gltf_to_vsrel.py <model.gltf> <out.vsrel>")
    doc = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    khr = doc["extensions"]["KHR_interactivity"]
    graph = khr["graphs"][khr.get("graph", 0)]
    head = f"// {Path(sys.argv[1]).name}'s KHR_interactivity graph, converted by tools/gltf_to_vsrel.py.\n"
    Path(sys.argv[2]).write_text(head + Converter(graph).convert(), encoding="utf-8")


if __name__ == "__main__":
    main()
