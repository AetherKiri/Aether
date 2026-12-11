"""Adapt the pinned Impacto host shader ABI to GLES 3.0."""

import pathlib
import re
import sys


STAGES = re.compile(r'const char\* (\w+)_(vert|frag) = R"MAGES\((.*?)\)MAGES";', re.S)
SAMPLER = re.compile(r'layout\(set=0,binding=([2-5])\) uniform sampler2D (\w+);')
VERTEX_BUFFER = 'layout(std430,set=0,binding=0) readonly buffer Vertices { float data[]; } vertices;'
ATTRIBUTES = {
    10: [('Position', 'vec2'), ('UV', 'vec2'), ('Tint', 'vec4'), ('MaskUV', 'vec2')],
    16: [('Position', 'vec3'), ('Normal', 'vec3'), ('UV', 'vec2'), ('BoneIndices', 'ivec4'), ('BoneWeights', 'vec4')],
}


def convert(name, kind, source):
    samplers = [(int(binding) - 2, sampler) for binding, sampler in SAMPLER.findall(source)]
    if len({slot for slot, _ in samplers}) != len(samplers):
        raise ValueError(f'Duplicate sampler binding in {name}.{kind}')
    params = re.search(r'uniform Params \{ vec4 v\[(\d+)\]; \} p;', source)
    if not params or not source.startswith('#version 450\n'):
        raise ValueError(f'Unknown host shader layout in {name}.{kind}')
    shader = source.replace('#version 450\n', '#version 300 es\nprecision highp float;\nprecision highp int;\n', 1)
    shader = shader.replace('layout(std140,set=0,binding=1)', 'layout(std140)')
    shader = SAMPLER.sub(r'uniform highp sampler2D \2;', shader)
    varyings = 'out' if kind == 'vert' else 'in'
    shader = re.sub(r'layout\(location=\d+\) ' + varyings + r' ', varyings + ' ', shader)
    stride = 0
    if kind == 'vert':
        loads = re.search(r'    int i = gl_VertexIndex \* (10|16);\n.*?(?=    shared_main\(\);)', shader, re.S)
        if not loads or VERTEX_BUFFER not in shader:
            raise ValueError(f'Unknown host vertex layout in {name}')
        stride = int(loads[1])
        declarations = []
        assignments = []
        for slot, (variable, value_type) in enumerate(ATTRIBUTES[stride]):
            # The packed ABI encodes even bone indices as floats.
            ptype = 'vec4' if value_type == 'ivec4' else value_type
            symbol = f'aether_attribute_{slot}'
            declarations.append(f'layout(location={slot}) in {ptype} {symbol};')
            assignments.append(f'    {variable} = {value_type}({symbol});\n')
        shader = shader[:loads.start()] + ''.join(assignments) + shader[loads.end():]
        shader = shader.replace(VERTEX_BUFFER, '\n'.join(declarations))
        # GLES has the original OpenGL depth convention. Leave the Y flip
        # in place so GL row 0 remains Impacto's top row for textures/scissor.
        shader = shader.replace('    gl_Position.z = (gl_Position.z + gl_Position.w) * 0.5;\n', '')
    if 'set=0' in shader or 'gl_VertexIndex' in shader:
        raise ValueError(f'Unconverted Vulkan syntax in {name}.{kind}')
    return shader, int(params[1]) * 16, stride, samplers


def generate(canonical, output):
    stages = STAGES.findall(canonical)
    if not stages or len(stages) != canonical.count('= R"MAGES('):
        raise ValueError('Could not read the pinned Impacto shader header')
    for kind, array in (('vert', 'kVertexShaders'), ('frag', 'kFragmentShaders')):
        output.write(f'constexpr ShaderStage {array}[] = {{\n')
        for name, stage, host_source in stages:
            if stage != kind:
                continue
            source, uniforms, stride, samplers = convert(name, stage, host_source)
            sampler_names = {slot: f'"{sampler}"' for slot, sampler in samplers}
            bindings = ', '.join(sampler_names.get(slot, 'nullptr') for slot in range(4))
            output.write(f'    {{Impacto::Host::Shaders::{name}_{stage}, "{name}_{stage}",\n')
            output.write(f'R"MAGES({source})MAGES", {uniforms}, {stride}, {{{bindings}}}}},\n')
        output.write('};\n')


if __name__ == '__main__':
    canonical_header, generated_header = map(pathlib.Path, sys.argv[1:])
    with generated_header.open('w', encoding='utf-8') as output:
        generate(canonical_header.read_text(encoding='utf-8'), output)
