# Calculator

Calculator is an interactive glTF sample that uses KHR_interactivity,
KHR_node_selectability and KHR_texture_transform. Select a key to type a
number; the display shows the result.

Calculator.gltf and Calculator.bin come unchanged from
[needle-tools/glTF-Test-Assets-Interactivity](https://github.com/needle-tools/glTF-Test-Assets-Interactivity/tree/main/Models/Calculator/glTF).
Needle donated the model for glTF testing. The model is licensed under the
[Creative Commons Attribution 4.0 International License](https://creativecommons.org/licenses/by/4.0/).

calculator.vsrel is the model's whole KHR_interactivity graph converted to
vsrel by tools/gltf_to_vsrel.py; vsrel_to_json compiles it back to a graph of
the same 639 operations. The pages workflow converts the model again and
requires the same program, then checks with tools/same_behavior.py that the
program leaves the display and the keys as the model's graph does on 100 random
timed sequences of key selections.
