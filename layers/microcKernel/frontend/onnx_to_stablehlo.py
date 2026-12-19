#!/usr/bin/env python3
# ONNX to StableHLO 1.22.0, the front door for tensor work (layers/vsekaiCommons/design/ACCELERATOR.md): jaxonnxruntime
# turns the ONNX graph into a JAX function, jax 0.12.0.1 lowers it, and the result is written as StableHLO text and as
# a portable artifact at exactly 1.22.0. onnxruntime 1.27.1 is the reference: the converted function must give its
# outputs on the same inputs, exactly for integer outputs and within a stated tolerance for floating point.
#
#   onnx_to_stablehlo.py <model.onnx> <out-prefix> [--seed N]   writes <out-prefix>.stablehlo.mlir and .mlirbc
#   onnx_to_stablehlo.py --self-test <dir>                       small models, then controls that must fail
#
# Any other jax, jaxlib or StableHLO version is refused rather than converted: the artifact's version is the contract.
import argparse
import os
import sys

import jax
import jaxlib
import numpy as np
import onnx
import onnxruntime
from jaxlib.mlir.dialects import stablehlo
from jaxonnxruntime.core import call_onnx
from onnx import TensorProto, helper

JAX_VERSION = "0.12.0.1"
STABLEHLO_VERSION = "1.22.0"
STABLEHLO_API_VERSION = 9
# onnxruntime 1.27.1 reads ONNX IR versions up to 13; onnx 1.23.2 writes 14 by default.
REFERENCE_IR_VERSION = 13
FLOAT_TOLERANCE = {"rtol": 1e-5, "atol": 1e-6}


class Refused(Exception):
    pass


def check_versions(expected_stablehlo=STABLEHLO_VERSION):
    found = (
        jax.__version__,
        jaxlib.__version__,
        stablehlo.get_current_version(),
        stablehlo.get_api_version(),
    )
    wanted = (JAX_VERSION, JAX_VERSION, expected_stablehlo, STABLEHLO_API_VERSION)
    if found != wanted:
        raise Refused(
            f"jax, jaxlib, StableHLO, API are {found}; only {wanted} is accepted"
        )


def sample_inputs(model, seed):
    """Deterministic inputs from the graph's declared shapes; a symbolic dimension is refused."""
    random = np.random.default_rng(seed)
    initializers = {tensor.name for tensor in model.graph.initializer}
    inputs = {}
    for value in model.graph.input:
        if value.name in initializers:
            continue
        tensor_type = value.type.tensor_type
        shape = []
        for dimension in tensor_type.shape.dim:
            if not dimension.HasField("dim_value"):
                raise Refused(
                    f"input {value.name} has a symbolic dimension; give it a fixed shape"
                )
            shape.append(dimension.dim_value)
        dtype = helper.tensor_dtype_to_np_dtype(tensor_type.elem_type)
        if np.issubdtype(dtype, np.integer):
            inputs[value.name] = random.integers(-100, 100, size=shape).astype(dtype)
        else:
            inputs[value.name] = random.standard_normal(size=shape).astype(dtype)
    return inputs


def compare(reference, converted):
    """Returns a list of differences: outputs must match onnxruntime's, exactly for integers."""
    problems = []
    if len(reference) != len(converted):
        return [f"{len(converted)} outputs, onnxruntime gives {len(reference)}"]
    for index, (expected, got) in enumerate(zip(reference, converted)):
        got = np.asarray(got)
        if expected.shape != got.shape or expected.dtype != got.dtype:
            problems.append(
                f"output {index}: {got.dtype}{got.shape}, onnxruntime gives {expected.dtype}{expected.shape}"
            )
        elif np.issubdtype(expected.dtype, np.integer) or expected.dtype == np.bool_:
            if not np.array_equal(expected, got):
                problems.append(f"output {index}: integers differ")
        elif not np.allclose(expected, got, equal_nan=True, **FLOAT_TOLERANCE):
            problems.append(
                f"output {index}: max difference {np.max(np.abs(expected - got)):.3g}"
            )
    return problems


def convert(model, prefix, seed=0, perturb=False):
    """Converts and checks one model; `perturb` plants a defect in the converted weights for the control."""
    check_versions()
    inputs = sample_inputs(model, seed)
    reference_model = onnx.ModelProto()
    reference_model.CopyFrom(model)
    reference_model.ir_version = min(reference_model.ir_version, REFERENCE_IR_VERSION)
    session = onnxruntime.InferenceSession(
        reference_model.SerializeToString(), providers=["CPUExecutionProvider"]
    )
    reference = session.run(None, inputs)
    ordered = [
        inputs[value.name] for value in model.graph.input if value.name in inputs
    ]
    function, parameters = call_onnx.call_onnx_model(model, ordered)
    if perturb:
        parameters = jax.tree_util.tree_map(
            lambda leaf: leaf + np.asarray(1, dtype=np.asarray(leaf).dtype), parameters
        )
    converted = jax.jit(function)(parameters, ordered)
    problems = compare(reference, converted)
    if problems:
        raise Refused("; ".join(problems))
    text = jax.jit(function).lower(parameters, ordered).as_text(dialect="stablehlo")
    artifact = stablehlo.serialize_portable_artifact_str(text, STABLEHLO_VERSION)
    # The artifact must read back: what is written is what the next stage will parse.
    stablehlo.deserialize_portable_artifact_str(artifact)
    with open(f"{prefix}.stablehlo.mlir", "w") as out:
        out.write(text)
    with open(f"{prefix}.stablehlo.mlirbc", "wb") as out:
        out.write(artifact)
    return text


def float_tensor(name, shape, seed):
    values = np.random.default_rng(seed).standard_normal(size=shape).astype(np.float32)
    return helper.make_tensor(name, TensorProto.FLOAT, shape, values.flatten().tolist())


def self_test_models():
    def model(name, nodes, inputs, outputs, initializers=()):
        graph = helper.make_graph(nodes, name, inputs, outputs, list(initializers))
        return name, helper.make_model(
            graph, opset_imports=[helper.make_opsetid("", 17)]
        )

    value = helper.make_tensor_value_info
    yield model(
        "matmul_relu",
        [
            helper.make_node("MatMul", ["x", "w"], ["m"]),
            helper.make_node("Relu", ["m"], ["y"]),
        ],
        [value("x", TensorProto.FLOAT, [8, 16])],
        [value("y", TensorProto.FLOAT, [8, 32])],
        [float_tensor("w", [16, 32], 1)],
    )
    yield model(
        "broadcast_arithmetic",
        [
            helper.make_node("Add", ["x", "b"], ["s"]),
            helper.make_node("Mul", ["s", "x"], ["y"]),
        ],
        [value("x", TensorProto.FLOAT, [4, 8])],
        [value("y", TensorProto.FLOAT, [4, 8])],
        [float_tensor("b", [8], 2)],
    )
    yield model(
        "conv_softmax",
        [
            helper.make_node("Conv", ["x", "k"], ["c"], pads=[1, 1, 1, 1]),
            helper.make_node("Softmax", ["c"], ["y"], axis=1),
        ],
        [value("x", TensorProto.FLOAT, [1, 3, 8, 8])],
        [value("y", TensorProto.FLOAT, [1, 4, 8, 8])],
        [float_tensor("k", [4, 3, 3, 3], 3)],
    )
    yield model(
        "integer_arithmetic",
        [
            helper.make_node("Mul", ["x", "x"], ["s"]),
            helper.make_node("Sub", ["s", "x"], ["y"]),
        ],
        [value("x", TensorProto.INT32, [16])],
        [value("y", TensorProto.INT32, [16])],
    )


def self_test(directory):
    os.makedirs(directory, exist_ok=True)
    for name, model in self_test_models():
        text = convert(model, os.path.join(directory, name))
        print(
            f"{name}: matches onnxruntime; {text.count('stablehlo.')} StableHLO operations"
        )
    # Controls: each must be refused.
    name, model = next(self_test_models())
    try:
        convert(model, os.path.join(directory, "control_perturbed"), perturb=True)
        raise SystemExit(
            "FAIL: a converted model with every weight off by one matched onnxruntime"
        )
    except Refused as refusal:
        print(f"control: refused perturbed weights ({refusal})")
    try:
        check_versions(expected_stablehlo="1.21.0")
        raise SystemExit("FAIL: the version check accepted StableHLO 1.22.0 as 1.21.0")
    except Refused as refusal:
        print(f"control: refused another StableHLO version ({refusal})")
    symbolic = helper.make_graph(
        [helper.make_node("Relu", ["x"], ["y"])],
        "symbolic",
        [helper.make_tensor_value_info("x", TensorProto.FLOAT, ["n"])],
        [helper.make_tensor_value_info("y", TensorProto.FLOAT, ["n"])],
    )
    try:
        convert(
            helper.make_model(symbolic, opset_imports=[helper.make_opsetid("", 17)]),
            os.path.join(directory, "control_symbolic"),
        )
        raise SystemExit("FAIL: a symbolic dimension was converted")
    except Refused as refusal:
        print(f"control: refused a symbolic dimension ({refusal})")
    print("ONNX_TO_STABLEHLO_PASS")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", nargs="?")
    parser.add_argument("prefix", nargs="?")
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--self-test", metavar="DIR")
    arguments = parser.parse_args()
    try:
        if arguments.self_test:
            self_test(arguments.self_test)
        elif arguments.model and arguments.prefix:
            convert(onnx.load(arguments.model), arguments.prefix, arguments.seed)
            print(
                f"wrote {arguments.prefix}.stablehlo.mlir and .mlirbc (StableHLO {STABLEHLO_VERSION})"
            )
        else:
            parser.error("give a model and an output prefix, or --self-test")
    except Refused as refusal:
        print(f"refused: {refusal}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
