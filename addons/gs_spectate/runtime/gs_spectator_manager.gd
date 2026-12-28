class_name GSSpectatorManager
extends Node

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

## The walks over the viewers in gs-sim, when it is installed.
var native := GSSpectatorNative.new()

var _views: Dictionary = {}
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

## [param changing] false is a promise to read only: it leaves a sleeping [method advance] asleep.
func view(key: String, changing := true) -> GSSpectatorView:
	if changing:
		recheck()
	var v: GSSpectatorView = _views.get(key, null)
	if v == null:
		v = GSSpectatorView.new(key)
		_views[key] = v
	return v


## Has the next [method advance] look at every viewer. For what the manager is not told: a team, a rule or [member target_filter] changed.
func recheck() -> void:
	_wake = -1


func is_spectating(key: String) -> bool:
	var v: GSSpectatorView = _views.get(key, null)
	return v != null and v.is_watching()


func viewers() -> PackedStringArray:
	var out := PackedStringArray()
	for id: String in _views:
		if (_views[id] as GSSpectatorView).mode != GSSpectatorView.Mode.NONE:
			out.append(id)
	out.sort()
	return out


## The viewers [method GSSpectatorHost.advance_client] acts on: gone, newly dead or alive again. Without gs-sim, none.
func news(present: PackedStringArray, seen_dead: Dictionary[String, bool]) -> PackedStringArray:
	var walk := native.ready(self)
	return walk.turns(_views, present, seen_dead) if walk != null else PackedStringArray()


func forget(key: String) -> void:
	_views.erase(key)
	if _camera != null:
		_camera.forget(key)


## Whether a viewer is allowed to watch anybody at all, and why not when they are not.
func may_spectate(key: String) -> GSResult:
	if rules.forbids_everything():
		return GSResult.fail(
			GSError.CODE_FORBIDDEN, "This server does not allow spectating."
		)

	var alive := bool(alive_fn.call(key)) if alive_fn.is_valid() else false
	if alive and not rules.allow_while_alive:
		return GSResult.fail(
			GSError.CODE_STATE, "A living player is playing, not watching."
		)
	if not alive and not rules.allow_while_dead:
		return GSResult.fail(
			GSError.CODE_FORBIDDEN, "Dead players may not watch on this server."
		)

	var team := int(team_fn.call(key)) if team_fn.is_valid() else 0
	if team <= 0 and not rules.allow_unassigned:
		return GSResult.fail(
			GSError.CODE_FORBIDDEN, "Join a side before watching."
		)

	return GSResult.success(null)


## Whether one viewer may watch one target, and why not when they may not.
##
## Public because a client draws the cycle list from it, and a client that guesses the
## rule shows a name the server will refuse.
func may_watch(key: String, target: String) -> GSResult:
	if target == key:
		return GSResult.fail(
			GSError.CODE_INVALID, "Nobody watches themselves."
		)

	var allowed := may_spectate(key)
	if not allowed.ok:
		return allowed

	if not _exists(target):
		return GSResult.fail(
			GSError.CODE_INVALID, "There is nobody called '%s'." % target
		)

	if not rules.cycle_includes_dead and alive_fn.is_valid() \
			and not bool(alive_fn.call(target)):
		return GSResult.fail(
			GSError.CODE_STATE, "%s is dead." % target
		)

	if rules.force_camera == 1 and team_fn.is_valid():
		var mine := int(team_fn.call(key))
		var theirs := int(team_fn.call(target))
		if mine > 0 and mine != theirs:
			return GSResult.fail(
				GSError.CODE_FORBIDDEN,
				"This server only lets you watch your own side."
			)

	if target_filter.is_valid() and not bool(target_filter.call(key, target)):
		return GSResult.fail(
			GSError.CODE_FORBIDDEN, "%s may not be watched." % target
		)

	return GSResult.success(null)


## Point a viewer at somebody.
func watch(
	key: String, target: String, mode: int = GSSpectatorView.Mode.FIRST_PERSON
) -> GSResult:
	if not authoritative:
		return GSResult.fail(
			GSError.CODE_STATE, "A mirroring spectator manager is told, not asked."
		)

	var allowed := may_watch(key, target)
	if not allowed.ok:
		return allowed

	var wanted := _permitted_mode(mode)
	var v := view(key)
	v.mode = wanted as GSSpectatorView.Mode
	v.target = target
	v.until_tick = -1
	view_changed.emit(key, int(v.mode), target)
	return GSResult.success(null)


## Change the camera without changing who is being watched.
func set_mode(key: String, mode: int) -> GSResult:
	var v := view(key)
	if mode == GSSpectatorView.Mode.ROAMING and not rules.roaming_permitted():
		return GSResult.fail(
			GSError.CODE_FORBIDDEN, "Roaming is not allowed on this server."
		)
	var allowed := may_spectate(key)
	if not allowed.ok:
		return allowed

	var wanted := _permitted_mode(mode)
	if wanted != mode:
		# Said out loud rather than silently corrected: a player who pressed a key and
		# got a different camera with no explanation reports it as a broken control.
		GSLog.debug(
			"spectate",
			"%s asked for %s and the server's policy gives %s."
				% [
					key,
					GSSpectatorView.Mode.keys()[mode],
					GSSpectatorView.Mode.keys()[wanted],
				]
		)
	if wanted == GSSpectatorView.Mode.ROAMING and v.mode != GSSpectatorView.Mode.ROAMING:
		# Start the free camera where the last one was, not at the origin: the first frame
		# of a roam that jumps across the map reads as a crash, and the spectator has to
		# find their way back to the action.
		var from := camera_of(key)
		if from != Transform3D.IDENTITY:
			v.free_position = from.origin
			v.free_basis = from.basis.orthonormalized()
	v.mode = wanted as GSSpectatorView.Mode
	v.until_tick = -1
	if not v.follows_target():
		v.target = ""
	view_changed.emit(key, int(v.mode), v.target)
	return GSResult.success(wanted)


## What the policy actually permits, given what was asked for.
func _permitted_mode(mode: int) -> int:
	if rules.forbids_everything():
		return GSSpectatorView.Mode.FIXED
	if rules.forces_first_person():
		# The genre's rule: "own team only" also means first person, because a chase
		# camera behind a team-mate sees round corners that team-mate cannot.
		if mode == GSSpectatorView.Mode.CHASE \
				or mode == GSSpectatorView.Mode.ROAMING:
			return GSSpectatorView.Mode.FIRST_PERSON
	if mode == GSSpectatorView.Mode.ROAMING and not rules.roaming_permitted():
		return GSSpectatorView.Mode.FIRST_PERSON
	return mode


## Whether this viewer may fly a free camera now. What a game asks before it offers the
## key, so a server with roaming off shows no prompt for it.
func can_roam(key: String) -> bool:
	return rules.roaming_permitted() and may_spectate(key).ok


## The free-roam key: into a roam from anything else, back onto a player from a roam.
##
## One key rather than two because a spectator who is roaming and wants to stop wants
## "back to the players", and a key that only enters would leave them to find the
## cycle key. Returns the mode the viewer ended in.
func toggle_roam(key: String) -> GSResult:
	var v := view(key)
	if v.mode != GSSpectatorView.Mode.ROAMING:
		return set_mode(key, GSSpectatorView.Mode.ROAMING)
	var back := next_target(key)
	if back.ok:
		return GSResult.success(int(view(key).mode))
	# Nobody to go back to (everyone left, or the policy shows nothing): the fixed camera
	# rather than staying out in the level.
	return set_mode(key, GSSpectatorView.Mode.FIXED)


## Stop watching. What a game calls when somebody respawns.
func stop(key: String) -> void:
	var v: GSSpectatorView = _views.get(key, null)
	if v == null:
		return
	v.mode = GSSpectatorView.Mode.NONE
	v.target = ""
	v.until_tick = -1
	v.killer = ""
	view_changed.emit(key, int(v.mode), "")


# --- Cycling ------------------------------------------------------------------

## Everybody this viewer is allowed to watch, in a stable order.
##
## Sorted by key rather than by join order: a list that reorders itself as players die
## makes "next" unpredictable, and a spectator pressing next twice expects to have moved
## two places rather than to be back where they started.
func targets_for(key: String) -> PackedStringArray:
	var out := PackedStringArray()
	if not participants_fn.is_valid():
		return out
	var all: Array = Array(participants_fn.call() as PackedStringArray)
	all.sort()
	for other: Variant in all:
		var name := str(other)
		if may_watch(key, name).ok:
			out.append(name)
	return out


func next_target(key: String) -> GSResult:
	return _cycle(key, 1)


func previous_target(key: String) -> GSResult:
	return _cycle(key, -1)


func _cycle(key: String, step: int) -> GSResult:
	var list := targets_for(key)
	if list.is_empty():
		return GSResult.fail(
			GSError.CODE_STATE, "There is nobody to watch."
		)
	var v := view(key)
	var at := -1
	for i in range(list.size()):
		if list[i] == v.target:
			at = i
			break
	var next := 0 if at < 0 else posmod(at + step, list.size())
	return watch(
		key, list[next],
		v.mode if v.follows_target() else GSSpectatorView.Mode.FIRST_PERSON
	)


# --- Events a game reports -----------------------------------------------------

## Somebody died. Starts the death camera, then the freeze camera, then a target.
##
## [b]The whole chain is here rather than in the game[/b] because it is three timers
## that have to hand over to each other, and every game that writes it itself gets the
## last hand-over wrong: the freeze camera ends and nothing takes over, so the player
## sits looking at their killer until they respawn.
func on_death(
	key: String, where: Vector3, by: String = "", tick: int = -1
) -> void:
	var at := tick if tick >= 0 else _tick
	var v := view(key)
	v.death_position = where
	v.killer = by
	# A death is a cut: eased from the last camera, the death camera slid in from wherever that was.
	if _camera != null:
		_camera.reset(key)

	if not authoritative:
		# Refused, and loudly. A mirror's [method advance] runs no timers, so a chain
		# started here would be a death camera that never hands over — the player sits on
		# it until they respawn, which is the exact failure this chain exists to prevent.
		# A mirror is TOLD its view: [method apply_wire], which carries the death
		# position. The place and the killer are kept, since they are true either way.
		push_error(
			"GSSpectatorManager.on_death on a mirror: the chain is the server's. "
			+ "Send the view with to_wire/apply_wire, or make this manager authoritative."
		)
		return

	if rules.forbids_everything():
		v.mode = GSSpectatorView.Mode.FIXED
		v.until_tick = -1
		view_changed.emit(key, int(v.mode), "")
		return

	if rules.death_cam_ticks > 0:
		v.mode = GSSpectatorView.Mode.DEATH_CAM
		v.target = ""
		v.until_tick = at + rules.death_cam_ticks
		view_changed.emit(key, int(v.mode), "")
		return

	_after_death_cam(v, at)


## The freeze camera, on whoever did it.
##
## Deliberately not filtered by [method may_watch]: your killer is on the other side,
## which every restrictive policy forbids, and the whole point of this camera is that
## you see them. It is a fixed frame for a fixed time, chosen by the server, and it
## hands over on its own — which is why [method advance] leaves timed cameras alone.
func _after_death_cam(v: GSSpectatorView, at: int) -> void:
	if rules.freeze_cam_ticks > 0 and v.killer != "" and _exists(v.killer):
		v.mode = GSSpectatorView.Mode.FREEZE_CAM
		v.target = v.killer
		v.until_tick = at + rules.freeze_cam_ticks
		view_changed.emit(v.key, int(v.mode), v.target)
		return
	_hand_over(v)


## The end of the chain: find somebody to watch, or sit still.
func _hand_over(v: GSSpectatorView) -> void:
	v.until_tick = -1
	var list := targets_for(v.key)
	if list.is_empty():
		v.mode = GSSpectatorView.Mode.FIXED
		v.target = ""
		view_changed.emit(v.key, int(v.mode), "")
		return
	v.mode = _permitted_mode(GSSpectatorView.Mode.FIRST_PERSON) as GSSpectatorView.Mode
	v.target = list[0]
	view_changed.emit(v.key, int(v.mode), v.target)


## Somebody respawned. Stops them watching.
func on_spawn(key: String) -> void:
	recheck()
	stop(key)


## Somebody left. Moves anybody watching them.
##
## [b]Call it after the roster has dropped them[/b], not before: the replacement is
## chosen from [member participants_fn], so a game that reports the departure first and
## removes the player second picks the player who just left.
func on_leave(key: String) -> void:
	recheck()
	forget(key)
	if not rules.auto_retarget:
		return
	for id: Variant in _views.keys():
		var v: GSSpectatorView = _views[id]
		if v.target != key:
			continue
		_retarget(v, &"left")


func _retarget(v: GSSpectatorView, reason: StringName) -> void:
	var from := v.target
	var list := targets_for(v.key)
	if list.is_empty():
		v.mode = GSSpectatorView.Mode.FIXED
		v.target = ""
		retargeted.emit(v.key, from, "", reason)
		return
	v.target = list[0]
	v.until_tick = -1
	if not v.follows_target():
		v.mode = _permitted_mode(
			GSSpectatorView.Mode.FIRST_PERSON
		) as GSSpectatorView.Mode
	retargeted.emit(v.key, from, v.target, reason)


# --- The tick ------------------------------------------------------------------

func advance(tick: int) -> void:
	_tick = tick

	# Recorded on a mirror too, and before the mirror returns. The camera is computed on
	# the machine that draws it, from the poses that machine has, and with a delay
	# [method camera_of] samples this ring and nothing else — so a mirror that recorded
	# nothing drew every followed camera at identity the moment a server turned the delay
	# on. What the mirror records is the delay's DISPLAY; its integrity is still the
	# server's, because a client that is sent live positions has them whatever its camera
	# shows. A server that means the delay withholds those positions from a spectator.
	if rules.delay_ticks > 0:
		history.record_from(tick, participants_fn.call() if participants_fn.is_valid() else PackedStringArray(), pose_fn)  # perf-lint: allow dynamic_call one ask of the roster a tick

	if not authoritative:
		# A mirror is told its view (see [method apply_wire]); the chain and the
		# retargeting are the server's decisions, so nothing below runs here.
		return

	if tick < _wake and tick > _swept:
		return
	_wake = tick
	_sweep(tick)
	_swept = tick
	# A handler of what the sweep emitted may have asked for another look.
	if _wake == tick:
		_wake = _next_wake(tick)


## The next tick with work: the first timed camera to run out, and [member recheck_ticks] at the latest.
func _next_wake(tick: int) -> int:
	var walk := native.ready(self)
	return walk.wake(_views, tick, recheck_ticks) if walk != null else tick + 1  # perf-lint: allow dynamic_call (gs-sim is asked by name)


## Applies what gs-sim finds on this tick: timed cameras that ran out, and viewers whose camera or target the rules no
## longer allow. A timed camera is the server's own choice and is left alone until it runs out: the freeze camera shows
## the killer, on the other team, exactly the target `force_camera 1` forbids.
func _sweep(tick: int) -> void:
	var walk := native.ready(self)
	if walk == null:
		return
	var due: Dictionary[String, int] = walk.due(_views, participants_fn.call() if participants_fn.is_valid() else PackedStringArray(), tick, native.bits(rules), target_filter)  # perf-lint: allow dynamic_call one ask of the roster a sweep
	for id: String in due:
		var v: GSSpectatorView = _views.get(id, null)
		if v == null or not v.is_watching():
			continue  # A handler of an earlier one stopped or dropped it.
		match int(due[id]):
			1:
				var was := v.mode
				if was == GSSpectatorView.Mode.DEATH_CAM:
					_after_death_cam(v, tick)
				else:
					_hand_over(v)
				timed_out.emit(v.key, int(was))  # perf-lint: allow emit_in_loop one viewer's camera ran out, rare per tick
			2:
				# An operator turned roaming off (or restricted the camera) while somebody was
				# out in the level; they go back onto a player rather than keep a camera the
				# server no longer allows.
				_retarget(v, &"roaming_off")
			3:
				# A spectator whose target disconnects or dies is looking at nothing, with no
				# input that obviously fixes it, and reports it as the game freezing.
				_retarget(v, &"unavailable")


# --- The camera ------------------------------------------------------------------

## Where a viewer's camera is, this tick.
##
## Returns a [Transform3D] and touches nothing. A game assigns it to its own rig, which
## is the only arrangement that works for a 3D camera, a 2D one and a replay viewer at
## the same time.
##
## gs-sim works it out whole, asking [member pose_fn] and [member body_fn] itself; identity without it, for somebody
## who watches nothing, and for a target nobody has a pose of.
func camera_of(key: String) -> Transform3D:
	return _camera.camera(self, key) if _camera != null else Transform3D.IDENTITY


## The same answer for a game on the XZ plane: a position and a facing angle.
func camera_2d_of(key: String) -> Array:
	var t := camera_of(key)
	var forward := -t.basis.z
	return [Vector2(t.origin.x, t.origin.z), atan2(forward.x, forward.z)]


## Move a roaming camera. The game feeds this from its own input sampler, because what
## a free camera's controls are is a game's decision and not this addon's.
func move_free(key: String, position: Vector3, basis: Basis) -> GSResult:
	var v := view(key, false)
	if v.mode != GSSpectatorView.Mode.ROAMING:
		return GSResult.fail(
			GSError.CODE_STATE, "%s is not roaming." % key
		)
	v.free_position = position
	v.free_basis = basis
	return GSResult.success(null)


func _exists(key: String) -> bool:
	if key == "" or not participants_fn.is_valid():
		return false
	return (participants_fn.call() as PackedStringArray).has(key)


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
