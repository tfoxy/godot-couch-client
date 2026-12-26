extends RefCounted
## The engine calls behind the camera wrapper, kept apart so a test can stand in for them.

## The player's answer, after request_permission() returned false.
signal permission_result(granted: bool)
## The camera delivered a frame.
signal frame_arrived

const PERMISSION := "android.permission.CAMERA"
const VIBRATION_MS := 80

## The engine keeps the first feed a process activates inside its own callbacks, so every later
## activation must use that same object. Nothing may turn monitoring off: that frees it.
static var _feed: CameraFeed

var _luma: CameraTexture


func supported() -> bool:
	return OS.has_feature("android")


## True when the permission is already granted. Otherwise permission_result follows.
func request_permission() -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	# The result comes from Android's UI thread.
	if not tree.on_request_permissions_result.is_connected(_on_permission):
		tree.on_request_permissions_result.connect(_on_permission, CONNECT_DEFERRED)
	return OS.request_permission(PERMISSION)


## Asks nothing of the player.
func permission_granted() -> bool:
	return PERMISSION in OS.get_granted_permissions()


## Whether open_settings() can do anything.
func can_open_settings() -> bool:
	return supported() and Engine.has_singleton("AndroidRuntime")


## The system's page about this app, where the camera can be allowed.
func open_settings() -> void:
	var java := Engine.get_singleton("JavaClassWrapper")
	var intent_class: Variant = java.call("wrap", "android.content.Intent")
	var uri_class: Variant = java.call("wrap", "android.net.Uri")
	var activity: Variant = Engine.get_singleton("AndroidRuntime").call("getActivity")
	var intent: Variant = intent_class.Intent("android.settings.APPLICATION_DETAILS_SETTINGS")
	intent.setData(uri_class.parse("package:" + str(activity.getPackageName())))
	activity.startActivity(intent)


func vibrate() -> void:
	Input.vibrate_handheld(VIBRATION_MS)


## Finds the back camera, or any camera when none says it faces back. Call after the permission.
func acquire() -> bool:
	if _feed == null:
		CameraServer.monitoring_feeds = true
		var feeds := CameraServer.feeds()
		for feed: CameraFeed in feeds:
			if feed.get_position() == CameraFeed.FEED_BACK:
				_feed = feed
				break
		if _feed == null and not feeds.is_empty():
			_feed = feeds[0]
	if _feed == null:
		return false
	# Frames come from the camera's thread.
	if not _feed.frame_changed.is_connected(_on_frame):
		_feed.frame_changed.connect(_on_frame, CONNECT_DEFERRED)
	return true


## Entries of {width, height, format}, in the order set_format() counts them.
func formats() -> Array:
	return _feed.get_formats()


## Only while the camera is inactive.
func set_format(index: int) -> bool:
	return _feed.set_format(index, {})


## Returns whether the camera is active afterwards.
func set_active(on: bool) -> bool:
	if _feed == null:
		return false
	_feed.feed_is_active = on
	return _feed.feed_is_active


func texture(which: CameraServer.FeedImage) -> Texture2D:
	var result := CameraTexture.new()
	result.camera_feed_id = _feed.get_id()
	result.which_feed = which
	return result


## The luma plane read back from the GPU, in the red channel.
func luma_image() -> Image:
	if _luma == null:
		_luma = texture(CameraServer.FEED_Y_IMAGE) as CameraTexture
	return _luma.get_image()


## How to turn and flip the picture so that it stands upright.
func transform() -> Transform2D:
	return _feed.feed_transform


func _on_permission(permission: String, granted: bool) -> void:
	if permission == PERMISSION:
		permission_result.emit(granted)


func _on_frame() -> void:
	frame_arrived.emit()
