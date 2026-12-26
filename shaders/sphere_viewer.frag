#include <flutter/runtime_effect.glsl>

uniform sampler2D uTexture;
uniform float uWidth;
uniform float uHeight;
uniform float uYaw;
uniform float uPitch;
uniform float uTanHalfFovY;
uniform float uAspect;

out vec4 fragColor;

void main() {
  vec2 ndc = (FlutterFragCoord().xy / vec2(uWidth, uHeight)) * 2.0 - 1.0;

  float cp = cos(uPitch);
  float sp = sin(uPitch);
  float cy = cos(uYaw);
  float sy = sin(uYaw);

  // Base ortonormal da câmera no referencial ENU (+Z = zênite).
  vec3 forward = vec3(cp * cy, cp * sy, sp);
  vec3 right = vec3(sy, -cy, 0.0);
  vec3 up = cross(right, forward);

  // Projeção perspectiva gnomônica (ndc.y = -1 no topo da tela).
  vec3 dir = normalize(
    forward + right * (ndc.x * uTanHalfFovY * uAspect) - up * (ndc.y * uTanHalfFovY)
  );

  // Convenção equiretangular GPano idêntica ao SphereReferencePanoramaGenerator:
  // lon = PI - 2*PI*u  =>  u = 0.5 - atan(dir.y, dir.x) / (2*PI)
  float u = fract(0.5 - atan(dir.y, dir.x) / 6.28318530718);
  float v = clamp(0.5 - asin(clamp(dir.z, -1.0, 1.0)) / 3.14159265359, 0.001, 0.999);
  fragColor = texture(uTexture, vec2(u, v));
}
