#pragma once

#include <regex>
#include <string>

namespace aether::native_host {

inline std::string NormalizeGlesFloatArrays(const std::string &source) {
    // Desktop GLSL accepts integer literals as float array elements.
    // The authored filter kernels use that syntax and GLES requires floats.
    static const std::regex array(R"((\bfloat\s*\[\s*\d+\s*\]\s*\()([\d.eE+, \t\r\n-]+)\))");
    static const std::regex integer(R"((^|,)(\s*[+-]?\d+)(\s*)(?=,|$))");
    std::string result;
    size_t offset = 0;
    for (auto match = std::sregex_iterator(source.begin(), source.end(), array);
         match != std::sregex_iterator(); ++match) {
        const auto position = static_cast<size_t>(match->position());
        result.append(source, offset, position - offset);
        result += (*match)[1].str();
        result += std::regex_replace((*match)[2].str(), integer, "$1$2.0$3");
        result += ')';
        offset = position + match->length();
    }
    if (offset == 0) return source;
    result.append(source, offset, std::string::npos);
    return result;
}

inline std::string WrapGlesProviderFragment(std::string source) {
    // Match the declarations accepted by the Metal provider's GLSL wrapper.
    static const std::regex version(R"(^[ \t]*#[ \t]*version\b[^\r\n]*(?:\r?\n|$))", std::regex::multiline);
    static const std::regex sampler(R"(\buniform\s+(?:(?:lowp|mediump|highp)\s+)?sampler2D\s+texture([0-7])\s*;)");
    static const std::regex parameters(R"(\buniform\s+(?:(?:lowp|mediump|highp)\s+)?vec4\s+parameters\s*\[\s*8\s*\]\s*;)");
    static const std::regex varying(R"(\bvarying\s+(?:(?:lowp|mediump|highp)\s+)?vec2\s+resultCoord0\s*;)");
    static const std::regex precision(R"(\bprecision\s+(?:lowp|mediump|highp)\s+\w+\s*;)");
    source = std::regex_replace(source, version, "");
    source = std::regex_replace(source, sampler, "uniform highp sampler2D texture$1;");
    source = std::regex_replace(source, parameters, "");
    source = std::regex_replace(source, varying, "");
    source = std::regex_replace(source, precision, "");
    return R"GLSL(#version 300 es
precision highp float;
precision highp int;
in vec2 resultCoord0;
out vec4 aether_color;
uniform vec4 parameters[8];
#define texture2D texture
#define gl_FragColor aether_color
)GLSL" + NormalizeGlesFloatArrays(source);
}

inline std::string WrapGlesArtemisFragment(std::string source) {
    static const std::regex directives(R"(^[ \t]*#[ \t]*(?:version|extension)\b[^\r\n]*(?:\r?\n|$))",
                                       std::regex::multiline);
    static const std::regex precision(R"(\bprecision\s+(?:lowp|mediump|highp)\s+\w+\s*;)");
    static const std::regex varying(R"(\b(?:varying|attribute)\s+[^;]+;)");
    static const std::regex output(R"(\bgl_FragData\s*\[\s*0\s*\])");
    source = std::regex_replace(source, directives, "");
    source = std::regex_replace(source, precision, "");
    source = std::regex_replace(source, varying, "");
    source = std::regex_replace(source, output, "aether_color");
    return R"GLSL(#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;
in vec2 resultCoord0;
layout(location = 0) out vec4 aether_color;
#define resultCoord1 resultCoord0
#define texture2D texture
#define gl_FragColor aether_color
)GLSL" + NormalizeGlesFloatArrays(source);
}

} // namespace aether::native_host
