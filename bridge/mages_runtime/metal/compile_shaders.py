"""Compile the pinned Impacto host shader strings into an embeddable Metal library."""

import concurrent.futures
import pathlib
import re
import subprocess
import sys


def compile_stage(directory, glslang, spirv_cross, sdk, deployment_flag, stage):
    name, kind, source = stage
    shader = directory / f"{name}.{kind}"
    shader.write_text(source, encoding="utf-8")
    spirv = shader.with_suffix(f".{kind}.spv")
    metal = shader.with_suffix(f".{kind}.metal")
    air = shader.with_suffix(f".{kind}.air")
    subprocess.run([glslang, "-V", "--quiet", "--target-env", "vulkan1.0", "-o", spirv, shader],
                   check=True)
    msl_platform = [] if sdk == "macosx" else ["--msl-ios"]
    subprocess.run([spirv_cross, spirv, "--msl", "--msl-decoration-binding", *msl_platform,
                    "--rename-entry-point", "main", name + "_" + kind, kind, "--output", metal],
                   check=True)
    subprocess.run(["xcrun", "-sdk", sdk, "metal", "-Wno-unused-variable",
                    deployment_flag, "-c", metal, "-o", air],
                   check=True)
    return air


def emit_stage(stage):
    name, kind, source = stage
    # Generate from the original ABI metadata. The converters may optimize
    # unused samplers or texture bindings out of a particular shader.
    slots = re.findall(r"layout\(set=0,binding=(\d+)\) uniform sampler2D", source)
    if any(int(slot) not in range(2, 6) for slot in slots):
        raise ValueError(f"unexpected MAGES texture binding in {name}.{kind}")
    texture_mask = sum(1 << (int(slot) - 2) for slot in set(slots))
    uniforms = re.search(r"uniform Params \{ vec4 v\[(\d+)\]", source)
    if uniforms is None:
        raise ValueError(f"missing MAGES uniform declaration in {name}.{kind}")
    vertices = re.search(r"gl_VertexIndex \* (\d+)", source)
    if kind == "vert" and vertices is None:
        raise ValueError(f"missing MAGES vertex stride in {name}.{kind}")
    stride = vertices[1] if vertices else "0"
    return (f'    {{Impacto::Host::Shaders::{name}_{kind}, "{name}_{kind}", {texture_mask}, '
            f'{int(uniforms[1]) * 16}, {stride}}},\n')


def main():
    output = pathlib.Path(sys.argv[1]).resolve()
    glslang, spirv_cross, sdk, deployment_flag = sys.argv[2:]
    canonical = (output / "host_shaders.h").read_text(encoding="utf-8")
    stages = re.findall(r'const char\* (\w+)_(vert|frag) = R"MAGES\((.*?)\)MAGES";',
                        canonical, re.S)
    if not stages or len(stages) != canonical.count('= R"MAGES('):
        raise ValueError("could not read all stages in the generated Impacto shader header")
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        air = list(pool.map(
            lambda stage: compile_stage(output, glslang, spirv_cross, sdk, deployment_flag, stage),
            stages))
    library = output / "Mages.metallib"
    subprocess.run(["xcrun", "-sdk", sdk, "metallib", *air, "-o", library], check=True)
    with (output / "metal_shaders.inc").open("w", encoding="utf-8") as generated:
        for kind, name in (("vert", "kVertexShaders"), ("frag", "kFragmentShaders")):
            generated.write(f"constexpr ShaderStage {name}[] = {{\n")
            for stage in stages:
                if stage[1] == kind:
                    generated.write(emit_stage(stage))
            generated.write("};\n")
        generated.write("constexpr uint8_t kMetalLibrary[] = {\n")
        binary = library.read_bytes()
        for offset in range(0, len(binary), 16):
            generated.write("    " + ", ".join(f"0x{byte:02x}" for byte in binary[offset:offset+16]) + ",\n")
        generated.write("};\n")


if __name__ == "__main__":
    main()
