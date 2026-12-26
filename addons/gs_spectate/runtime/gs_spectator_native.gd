class_name GSSpectatorNative
extends RefCounted

## The walks over the spectators, in gs-sim ([code]GSSimSpectate[/code]) when it is installed: it names the viewers with
## something to do and [GSSpectatorManager] does it. gs-sim is optional and found by name; without it the script walks.

const CLASS := &"GSSimSpectate"

## False walks in script.
static var enabled := true

## [code]() -> Variant[/code]: the game's players, int id to an object whose [code]health.alive[/code] is what
## [code]alive_fn[/code] answers. gs-sim then reads them without a call a player. Unset, or null: it asks
## [code]alive_fn[/code]. Asked once a walk.
var players_fn: Callable = Callable()

## [code](player: Object) -> bool[/code]: whether a player of [member players_fn] may be read so; [code]alive_fn[/code] is
## asked for any other. Asked once a script. Unset, all may.
var plain_fn: Callable = Callable()

var _walk: Object = null
var _missing := false


## The native walk, or null for the script's.
func ready(manager: GSSpectatorManager) -> Object:
	if _missing or not enabled or not manager.participants_fn.is_valid():
		return null
	if _walk == null:
		if not ClassDB.class_exists(CLASS):
			_missing = true
			return null
		_walk = ClassDB.instantiate(CLASS)
	var players: Variant = players_fn.call() if players_fn.is_valid() else null
	_walk.setup(manager.alive_fn, manager.team_fn, players, plain_fn)
	return _walk


## [param rules] as [code]GSSimSpectate[/code] takes them. A [param filter] only the script can ask leaves each choice to it.
static func bits(rules: GSSpectatorRules, filter: Callable) -> int:
	return (1 if rules.auto_retarget else 0) | (2 if rules.roaming_permitted() else 0) \
			| (4 if rules.allow_while_alive else 0) | (8 if rules.allow_while_dead else 0) \
			| (16 if rules.allow_unassigned else 0) | (32 if rules.cycle_includes_dead else 0) \
			| (64 if rules.force_camera == 1 else 0) \
			| (128 if rules.forbids_everything() or filter.is_valid() else 0)
