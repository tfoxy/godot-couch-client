extends RefCounted
## Who a setting affects and where the panel lists it. This is the only place
## that reads a setting's "scope" and "group".
##
## A scope or group that this table does not name has no kind: its row is not
## shown, and it is never treated as this device's or as the host's.

const Texts = preload("res://shell/ui/texts.gd")

const Schema = preload("res://shell/session/settings_schema.gd")

const PLATFORM := "native"
const UNKNOWN := ""
const DEVICE := "device"
const SEAT := "seat"
const ALL_SEATS := "all_seats"

## From the narrowest to the widest. "sent" values go to the host; "marked" rows
## carry the kind's name.
static var KINDS := {
	DEVICE: {"name": Texts.t("common.device"), "marked": false, "sent": false},
	SEAT: {"name": Texts.t("settings.this_seat"), "marked": false, "sent": true},
	ALL_SEATS: {"name": Texts.t("settings.all_seats"), "marked": true, "sent": true},
}
## A setting without a scope is a device setting.
const SCOPES := {"device": DEVICE, "seat": SEAT, "host": ALL_SEATS}
## In the order the panel lists them. A setting without a group is a performance one.
static var GROUPS := {
	"performance": {"name": Texts.t("settings.performance"), "icon": "performance"},
	"display": {"name": Texts.t("settings.display"), "icon": "display"},
	"readability": {"name": Texts.t("settings.readability"), "icon": "readability"},
	"controls": {"name": Texts.t("settings.controls"), "icon": "controls"},
	"sound": {"name": Texts.t("settings.sound"), "icon": "sound"},
	"advanced": {"name": Texts.t("settings.advanced"), "icon": "advanced"},
}


static func kind(item: Dictionary) -> String:
	var scope: Variant = item.get("scope", "device")
	if not SCOPES.has(scope) or group(item) == UNKNOWN:
		return UNKNOWN
	return SCOPES[scope]


static func group(item: Dictionary) -> String:
	var value: Variant = item.get("group", "performance")
	return value if GROUPS.has(value) else UNKNOWN


static func marked(of: String) -> bool:
	return KINDS.has(of) and KINDS[of].marked


static func sent(of: String) -> bool:
	return KINDS.has(of) and KINDS[of].sent


## A choice about this player alone, which this device keeps. A host setting
## belongs to the host.
static func players_own(item: Dictionary) -> bool:
	return kind(item) in [DEVICE, SEAT]


static func supported(item: Dictionary) -> bool:
	return Schema.supports_platform(item, PLATFORM)


## The settings a preset names that this platform supports.
static func named(preset: Dictionary, settings: Array) -> Array[Dictionary]:
	var items: Array[Dictionary] = []
	for item: Dictionary in settings:
		if supported(item) and preset.values.has(item.key):
			items.append(item)
	return items


## The widest kind among the items; unknown when there are none or one is unknown.
static func widest(items: Array[Dictionary]) -> String:
	var order := KINDS.keys()
	var found := -1
	for item: Dictionary in items:
		var index := order.find(kind(item))
		if index < 0:
			return UNKNOWN
		found = maxi(found, index)
	return UNKNOWN if found < 0 else order[found]


## Range values are equal when they are the same selectable tick.
static func same(item: Dictionary, a: Variant, b: Variant) -> bool:
	if item.type == "range":
		return roundf(Schema.range_ticks(item, a)) == roundf(Schema.range_ticks(item, b))
	return a == b


## The changed values the host must be told about.
static func to_send(settings: Array, changed: Dictionary) -> Dictionary:
	var values := {}
	for item: Dictionary in settings:
		if changed.has(item.key) and sent(kind(item)):
			values[item.key] = changed[item.key]
	return values
