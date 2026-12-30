class_name GSSpectatorNative
extends RefCounted

## The tick over the spectators is gs-sim's ([code]GSSimSpectate[/code]), whole: it finds the viewers something happened to and
## calls [GSSpectatorManager] for those. There is no script walk; without gs-sim one error says so and no view moves by itself.

const CLASS := &"GSSimSpectate"

## [code]() -> Variant[/code]: the game's players, int id to an object whose [code]health.alive[/code] is what
## [code]alive_fn[/code] answers. gs-sim then reads them without a call a player. Unset, or null: it asks
## [code]alive_fn[/code]. Asked once a walk.
var players_fn: Callable = Callable()

## [code](player: Object) -> bool[/code]: whether a player of [member players_fn] may be read so; [code]alive_fn[/code] is
## asked for any other. Asked once a script. Unset, all may.
var plain_fn: Callable = Callable()

var _walk: Object = null


## The walk, or null (told once) without gs-sim.
func ready() -> Object:
	if _walk == null:
		_walk = GSNativeHooks.make(CLASS, "spectators are not moved and there is no delay")
	return _walk


## [param rules] as [code]GSSimSpectate[/code] takes them; it asks once a sweep.
static func bits(rules: GSSpectatorRules) -> int:
	return (1 if rules.auto_retarget else 0) | (2 if rules.roaming_permitted() else 0) \
			| (4 if rules.allow_while_alive else 0) | (8 if rules.allow_while_dead else 0) \
			| (16 if rules.allow_unassigned else 0) | (32 if rules.cycle_includes_dead else 0) \
			| (64 if rules.force_camera == 1 else 0) \
			| (128 if rules.forbids_everything() else 0)
