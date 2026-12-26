shader_type canvas_item;
// The camera's two planes to RGB: BT.601, full range.

uniform sampler2D luma : filter_linear;
uniform sampler2D chroma : filter_linear;

void fragment() {
	float y = texture(luma, UV).r;
	vec2 c = texture(chroma, UV).rg - vec2(0.5);
	COLOR = vec4(y + 1.402 * c.y, y - 0.344136 * c.x - 0.714136 * c.y, y + 1.772 * c.x, 1.0);
}
