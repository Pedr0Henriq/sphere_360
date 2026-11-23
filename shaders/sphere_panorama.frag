#include <flutter/runtime_effect.glsl>

uniform sampler2D uTexture;
uniform float uQw;
uniform float uQx;
uniform float uQy;
uniform float uQz;
uniform float uTanH;
uniform float uTanV;
uniform float uAspect;
uniform float uWidth;
uniform float uHeight;

out vec4 fragColor;

vec3 rotateByQuaternion(vec3 value) {
  vec3 q = vec3(uQx, uQy, uQz);
  vec3 t = 2.0 * cross(q, value);
  return value + uQw * t + cross(q, t);
}

void main() {
  vec2 uv = FlutterFragCoord().xy / vec2(uWidth, uHeight);
  vec2 screen = (uv * 2.0 - 1.0);
  vec3 local = normalize(vec3(screen.x * uTanH, -screen.y * uTanV, -1.0));
  vec3 global = rotateByQuaternion(local);
  float heading = atan(global.x, global.y);
  float elevation = asin(clamp(global.z, -1.0, 1.0));
  float atlasU = fract(heading / (2.0 * 3.14159265359) + 0.5);
  float atlasV = 0.5 - elevation / 3.14159265359;
  fragColor = texture(uTexture, vec2(atlasU, atlasV));
}
