extends RefCounted
## The system's Wi-Fi page, which only Android lets an app open. A test stands in for it.


func can_open() -> bool:
	return OS.has_feature("android") and Engine.has_singleton("AndroidRuntime")


func open() -> void:
	var java := Engine.get_singleton("JavaClassWrapper")
	var intent_class: Variant = java.call("wrap", "android.content.Intent")
	var activity: Variant = Engine.get_singleton("AndroidRuntime").call("getActivity")
	activity.startActivity(intent_class.Intent("android.settings.WIFI_SETTINGS"))
