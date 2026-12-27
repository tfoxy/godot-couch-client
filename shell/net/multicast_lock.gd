extends RefCounted
## Android hands an app broadcast datagrams only while it holds a multicast lock. Elsewhere
## this does nothing. A test stands in for it.

## The system's `WifiManager.MulticastLock`, made on first use.
var _lock: Variant


func acquire() -> void:
	if _lock == null:
		if not OS.has_feature("android") or not Engine.has_singleton("AndroidRuntime"):
			return
		var context: Variant = Engine.get_singleton("AndroidRuntime").call("getApplicationContext")
		var wifi: Variant = context.getSystemService("wifi")
		if wifi == null:
			return
		_lock = wifi.createMulticastLock("couch-client")
		if _lock == null:
			return
		_lock.setReferenceCounted(false)
	_lock.acquire()


func release() -> void:
	if _lock != null and _lock.isHeld():
		_lock.release()
