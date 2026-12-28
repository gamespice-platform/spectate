class_name GSSpectatorNative
extends RefCounted

## The walks over the spectators are gs-sim's ([code]GSSimSpectate[/code]): it names the viewers with something to do and
## [GSSpectatorManager] does it. There is no script walk; without gs-sim one error says so and no view moves by itself.

const CLASS := &"GSSimSpectate"

## [code]() -> Variant[/code]: the game's players, int id to an object whose [code]health.alive[/code] is what
## [code]alive_fn[/code] answers. gs-sim then reads them without a call a player. Unset, or null: it asks
## [code]alive_fn[/code]. Asked once a walk.
var players_fn: Callable = Callable()

## [code](player: Object) -> bool[/code]: whether a player of [member players_fn] may be read so; [code]alive_fn[/code] is
## asked for any other. Asked once a script. Unset, all may.
var plain_fn: Callable = Callable()

var _walk: Object = null
static var _told := false


## The walk, or null (told once) without gs-sim.
func ready(manager: GSSpectatorManager) -> Object:
	if _walk == null:
		_walk = make(CLASS)
		if _walk == null:
			return null
	var players: Variant = players_fn.call() if players_fn.is_valid() else null
	_walk.setup(manager.alive_fn, manager.team_fn, players, plain_fn)
	return _walk


## A new [param cls] of gs-sim's, or null, told once.
static func make(cls: StringName) -> Object:
	if ClassDB.class_exists(cls):
		return ClassDB.instantiate(cls)
	if not _told:
		_told = true
		push_error("gs-spectate needs GameSpice Sim (%s): spectators are not moved and there is no delay" % cls)
	return null


## [param rules] as [code]GSSimSpectate[/code] takes them. A [param filter] only the script can ask leaves each choice to it.
static func bits(rules: GSSpectatorRules, filter: Callable) -> int:
	return (1 if rules.auto_retarget else 0) | (2 if rules.roaming_permitted() else 0) \
			| (4 if rules.allow_while_alive else 0) | (8 if rules.allow_while_dead else 0) \
			| (16 if rules.allow_unassigned else 0) | (32 if rules.cycle_includes_dead else 0) \
			| (64 if rules.force_camera == 1 else 0) \
			| (128 if rules.forbids_everything() or filter.is_valid() else 0)
