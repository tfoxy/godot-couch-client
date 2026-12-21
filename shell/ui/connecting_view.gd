extends Control

signal cancelled

const ScreenLayout = preload("screen_layout.gd")

@onready var _area: Control = $SafeArea
@onready var _message: Label = %Message


func _ready() -> void:
	%Cancel.pressed.connect(func() -> void: cancelled.emit())
	resized.connect(_fit)
	_fit()


func _notification(what: int) -> void:
	if is_node_ready() and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


func present(host_name: String) -> void:
	_message.text = "Connecting to %s…" % ScreenLayout.display_text(host_name)
	show()
	_fit()
	%Cancel.grab_focus()


func _fit() -> void:
	ScreenLayout.fit_phone(self, _area)


func report(text: String) -> void:
	_message.text = ScreenLayout.display_text(text)
