extends RefCounted
## Range arithmetic and platform selection for validated session settings.

const PLATFORMS: Array[String] = ["native", "web"]
# Allow the floating-point error from decimal steps such as 0.1 + 0.2.
const STEP_TOLERANCE: float = 0.000000001


static func supports_platform(item: Dictionary, platform: String) -> bool:
	return platform in item.get("platforms", PLATFORMS)


static func range_ticks(item: Dictionary, value: float) -> float:
	var start: float = item["min"]
	var step: float = item["step"]
	var offset: float = value - start
	return offset / step if is_finite(offset) else value / step - start / step


static func range_last_tick(item: Dictionary) -> float:
	var ticks: float = range_ticks(item, item["max"])
	var nearest: float = roundf(ticks)
	return nearest if absf(ticks - nearest) <= STEP_TOLERANCE else floorf(ticks)


static func range_value(item: Dictionary, ticks: float) -> float:
	var start: float = item["min"]
	var step: float = item["step"]
	var offset: float = ticks * step
	var value: float = start + offset if is_finite(offset) else (ticks + start / step) * step
	return clampf(value, start, item["max"])
