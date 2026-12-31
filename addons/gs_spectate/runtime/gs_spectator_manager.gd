class_name GSSpectatorManager
extends GSSimSpectatorManager

## Who is watching whom, what they are allowed to watch, and where the camera is.
##
## [codeblock]
## var spectate := GSSpectatorManager.new()
## spectate.participants_fn = roster.keys
## spectate.team_fn = match_node.team_of
## spectate.alive_fn = world.is_alive
## spectate.pose_fn = world.eye_transform_of
## add_child(spectate)
##
## # when somebody dies:
## spectate.on_death("ada", where_they_fell, "bob", tick)
##
## # once a tick, and then once a frame for the camera:
## spectate.advance(tick)
## camera.global_transform = spectate.camera_of("ada")
## [/codeblock]
##
## [b]It computes a transform and never touches a camera.[/b] Same rule as GameSpice UI's "no
## art": a [Camera3D] belongs to the game's rig, a 2D game has a [Camera2D], and a
## replay viewer has neither. [method camera_of] returns a [Transform3D];
## [method camera_2d_of] returns a position and an angle for a game on the XZ plane.
##
## [b]It does read the level, when asked to.[/b] With [member camera_world] set, the two
## modes whose camera is somewhere nobody stands (behind a target, above a body) are pulled
## in front of whatever is between them and their pivot, each viewer with an ease of their
## own, so two asked for in one frame do not ease each other's cameras. Without it the death camera of somebody killed against a wall was a
## frame of that wall (the first play test, 2026-10-11).
##
## [b]The interesting half is not the camera.[/b] Almost everything here exists because
## somebody used a spectator view to cheat, and the two features that matter are the
## force-camera policy and the delay.

## A viewer changed what they are looking at.
signal view_changed(key: String, mode: int, target: String)

## A viewer's target went away and they were moved to somebody else.
signal retargeted(key: String, from: String, to: String, reason: StringName)

## A timed camera — the death cam, the freeze cam — ran out.
signal timed_out(key: String, mode: int)

@export var rules: GSSpectatorRules = null

@export var authoritative: bool = true

## Cameras a map placed, for [constant GSSpectatorView.Mode.FIXED] and for the
## "nobody may watch" policy, which has to put the camera somewhere.
@export var fixed_cameras: Array[Transform3D] = []

## Everybody who could be watched. [code]() -> PackedStringArray[/code]
var participants_fn: Callable = Callable()

## [code](key: String) -> int[/code]. Zero is no team.
var team_fn: Callable = Callable()

## [code](key: String) -> bool[/code]
var alive_fn: Callable = Callable()

## Where somebody's eyes are. [code](key: String) -> Transform3D[/code]
##
## The eye transform rather than the body's: a chase camera derived from a capsule's
## origin sits in the floor, and a first-person camera derived from one is at the knees.
var pose_fn: Callable = Callable()

## (key: String) -> Vector3: where that dead player's body (ragdoll) is now, or
## Vector3.INF for none. Read by the death camera under [member GSSpectatorRules.death_cam_on_body].
var body_fn: Callable = Callable()

## An extra rule about who may be watched. [code](viewer, target) -> bool[/code]
var target_filter: Callable = Callable()

## Ticks between two looks at every viewer's target. 0 looks every tick. Above 0, [method advance] sleeps until a timed camera runs out,
## this many ticks passed, or a death, a spawn, a departure, a view change or [method recheck] woke it.
@export var recheck_ticks: int = 0

var history: GSSpectatorHistory = null

## The level a chase or death camera must stay out of. Null: transforms are returned as
## computed, through walls and all (a headless server, a 2D game).
var camera_world: World3D = null

## Layers the chase and death cameras stop against: the level, not the players.
var camera_mask: int = 1

## The tick over the viewers, in gs-sim.
var native := GSSpectatorNative.new()

var _views: Dictionary = {}
var _view_script: Script = GSSpectatorView
var _result_script: Script = GSResult
## gs-sim's [code]GSSimSpectateCamera[/code]: where each viewer's camera is, and what it keeps between frames. Null without it.
var _camera: Object = GSNativeHooks.make(&"GSSimSpectateCamera", "spectators are not moved and there is no delay")
var _tick: int = 0
## The next tick [method advance] has work on, and the last it did it on (a tick before that is a clock that restarted).
var _wake: int = 0
var _swept: int = 0


func _init() -> void:
	if rules == null:
		rules = GSSpectatorRules.new()
	history = GSSpectatorHistory.new(rules.history_ticks)


func setup() -> GSResult:
	if rules == null:
		rules = GSSpectatorRules.new()
	var res := rules.validate()
	if not res.ok:
		return res.wrap("spectator rules")

	# The history has to outlast the delay or the camera asks for a tick that has been
	# thrown away and silently shows the oldest one it still has — which looks like a
	# camera that lags, not like a setting that is wrong.
	history.set_capacity(maxi(rules.history_ticks, rules.delay_ticks + 2))
	return GSResult.success(null)


# --- Views -------------------------------------------------------------------


# --- Cycling ------------------------------------------------------------------


# --- Events a game reports -----------------------------------------------------


# --- The tick ------------------------------------------------------------------


# --- The camera ------------------------------------------------------------------


# --- The wire --------------------------------------------------------------------

func to_wire(key: String) -> Dictionary:
	var v: GSSpectatorView = _views.get(key, null)
	return {"k": key, "v": v.to_wire() if v != null else {}}


func apply_wire(w: Dictionary) -> void:
	var key := str(w.get("k", ""))
	if key == "":
		return
	var packed: Dictionary = w.get("v", {})
	if packed.is_empty():
		return
	view(key).apply_wire(packed)


func describe() -> Dictionary:
	return {
		"authoritative": authoritative,
		"viewers": viewers().size(),
		"delay": rules.delay_ticks if rules != null else 0,
		"history": history.size() if history != null else 0,
		"clipped": camera_world != null,
		"tick": _tick,
	}


func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()
	out.append(
		"GSSpectatorManager %s tick=%d force_camera=%d delay=%d"
			% [
				"authoritative" if authoritative else "mirroring",
				_tick,
				rules.force_camera if rules != null else 0,
				rules.delay_ticks if rules != null else 0,
			]
	)
	for key in viewers():
		out.append((_views[key] as GSSpectatorView).describe_line())
	return out
