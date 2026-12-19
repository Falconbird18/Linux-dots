#version 440

layout(location = 0) in vec4 qt_Vertex;
layout(location = 1) in vec2 qt_MultiTexCoord0;
layout(location = 0) out vec2 qt_TexCoord0;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 startBounds;
    vec2 endCenter;
    float progress;
};

void main() {
    vec2 uv = qt_MultiTexCoord0;
    qt_TexCoord0 = uv;

    vec2 start = startBounds.xy + uv * startBounds.zw;
    vec2 square = uv * 2.0 - 1.0;
    vec2 disk = square * sqrt(1.0 - 0.5 * square.yx * square.yx);
    vec2 end = endCenter + 4.0 * disk;

    // Pull the edge facing the destination ahead of the trailing edge.
    vec2 travel = endCenter - startBounds.xy - startBounds.zw * 0.5;
    vec2 direction = travel / max(1.0, abs(travel.x) + abs(travel.y));
    float leadingEdge = 0.5 + dot(uv - 0.5, direction);
    float bend = sin(3.14159265 * progress);
    float advance = 0.29 * (2.0 * leadingEdge - 1.0) * bend;
    float crossAxis = abs(direction.y);
    vec2 timing = clamp(progress + advance * vec2(0.55 + 0.45 * crossAxis,
                                                 1.0 - 0.45 * crossAxis), 0.0, 1.0);
    gl_Position = qt_Matrix * vec4(mix(start, end, timing), 0.0, 1.0);
}
