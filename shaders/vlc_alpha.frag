#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform sampler2D uVideo;
out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  // Color and mask share one decoded frame so seeking cannot desynchronize them.
  vec2 colorUV = vec2(0.5 * uv.x, uv.y);
  vec3 rgb = texture(uVideo, colorUV).rgb;
  float alpha = texture(uVideo, colorUV + vec2(0.5, 0.0)).r;
  fragColor = vec4(rgb * alpha, alpha);
}
