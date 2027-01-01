package com.shijie.player

internal object AnimeShaderCode {
    const val vertex = """#version 300 es
in vec4 aPosition;
out vec2 uv;
void main() {
    gl_Position = aPosition;
    uv = aPosition.xy * 0.5 + 0.5;
}
"""

    private const val header = """#version 300 es
precision highp float;
precision highp sampler2D;
uniform sampler2D uInput;
uniform vec2 uStep;
in vec2 uv;
out vec4 color;
"""

    private const val reconstruct = """
uniform sampler2D uBase;
float residual(ivec2 pixel) {
    ivec2 p = clamp(pixel, ivec2(0), textureSize(uInput, 0) * 2 - 1);
    return texelFetch(uInput, p / 2, 0)[(1 - p.y % 2) * 2 + p.x % 2];
}
void main() {
    vec2 coords = uv * 2.0 / uStep - 0.5;
    ivec2 p = ivec2(floor(coords));
    vec2 f = fract(coords);
    float delta = mix(
        mix(residual(p), residual(p + ivec2(1, 0)), f.x),
        mix(residual(p + ivec2(0, 1)), residual(p + ivec2(1, 1)), f.x), f.y);
    color = vec4(clamp(texture(uBase, uv).rgb + delta, 0.0, 1.0), 1.0);
}
"""

    fun fragments(model: String): List<String> {
        val passes = model.split("//!DESC").drop(1)
        require(passes.size == 5 && passes.last().contains("Depth-to-Space"))
        return passes.dropLast(1).map { pass ->
            val input = pass.substringAfter("//!BIND ").substringBefore('\n').trim()
            val body = pass.substring(pass.indexOf("#define go_0"))
            header + """
#define ${input}_texOff(offset) texture(uInput, uv + (offset) * vec2(uStep.x, -uStep.y))
$body
void main() { color = hook(); }
"""
        } + (header + reconstruct)
    }
}
