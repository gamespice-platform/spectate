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
## in front of whatever is between them and their pivot, through GameSpice Core's
## [GSCameraProbe]: one per viewer, so two viewers asked for in one frame do not ease each
## other's cameras. Without it the death camera of somebody killed against a wall was a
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

## Metres above where somebody fell that the death camera's pivot is: a point inside where
## their body was, so clear of the level, from which the camera is pulled in.
const DEATH_PIVOT_HEIGHT := 1.0

## How far back from the body, and how high, the death camera stands when the killer is
## behind the level from where it would look, or standing over the body ([method _stand_back]).
const DEATH_BACK_DISTANCE := 2.5
const DEATH_BACK_HEIGHT := 1.8

## Metres (across the floor) within which a killer counts as standing over the body: the
## death camera stands back then too, or its eye is above their head looking at their feet.
const DEATH_NEAR_DISTANCE := 2.0

var _views: Dictionary = {}
var _probes: Dictionary = {}
## Per viewer: the death the camera last framed and whether its killer was hidden then.
## Decided once a death, so a killer walking in and out of a doorway does not cut the
## camera between two places for the whole of the death cam.
var _death_framing: Dictionary = {}
## Which way the stand-back goes, chosen once a death.
var _back := GSSpectatorBackDirection.new()
var _tick: int = 0
## The next tick [method advance] has work on, and the last it did it on (a tick before that is a clock that restarted).
var _wake: int = 0
var _swept: int = 0
## Whether the last [method _pose_of] found a pose (it returns a transform, not a pair).
var _pose_found: bool = false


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


func forget(key: String) -> void:
	_views.erase(key)
	_probes.erase(key)
	_death_framing.erase(key)
	_back.forget(key)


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
	var probe: GSCameraProbe = _probes.get(key, null)
	if probe != null:
		probe.reset()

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
	# [method _pose_of] samples this ring and nothing else — so a mirror that recorded
	# nothing drew every followed camera at identity the moment a server turned the delay
	# on. What the mirror records is the delay's DISPLAY; its integrity is still the
	# server's, because a client that is sent live positions has them whatever its camera
	# shows. A server that means the delay withholds those positions from a spectator.
	if rules.delay_ticks > 0:
		history.record_owned(tick, _poses())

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
	if recheck_ticks <= 0:
		return tick
	var next := tick + recheck_ticks
	for id: Variant in _views:
		var v: GSSpectatorView = _views[id]
		if v.is_timed():
			next = mini(next, v.until_tick)
	return next


## Runs out the timed cameras and moves every viewer whose target may not be watched any more.
func _sweep(tick: int) -> void:
	for id: Variant in _views.keys():
		var v: GSSpectatorView = _views[id]
		if not v.is_watching():
			continue

		if v.is_timed() and tick >= v.until_tick:
			var was := v.mode
			if was == GSSpectatorView.Mode.DEATH_CAM:
				_after_death_cam(v, tick)
			else:
				_hand_over(v)
			timed_out.emit(v.key, int(was))  # perf-lint: allow emit_in_loop one viewer's camera ran out, rare per tick
			continue

		if not rules.auto_retarget:
			continue
		if v.is_timed():
			# The server's own choice, which hands over when it runs out. The freeze camera shows the killer,
			# on the other team: exactly the target `force_camera 1` forbids, so the policy must not touch it.
			continue
		if v.mode == GSSpectatorView.Mode.ROAMING and not rules.roaming_permitted():
			# An operator turned roaming off (or restricted the camera) while somebody was
			# out in the level; they go back onto a player rather than keep a camera the
			# server no longer allows.
			_retarget(v, &"roaming_off")
			continue
		if not v.follows_target() or v.target == "":
			continue
		if may_watch(v.key, v.target).ok:
			continue
		# A spectator whose target disconnects or dies is looking at nothing, with no
		# input that obviously fixes it, and reports it as the game freezing.
		_retarget(v, &"unavailable")


## This tick's poses, a fresh dictionary the history ring keeps (one per recorded tick is the ring).
func _poses() -> Dictionary:
	var out: Dictionary = {}  # perf-lint: allow alloc the ring's frame for this tick, kept by record_owned
	if not pose_fn.is_valid() or not participants_fn.is_valid():
		return out
	for key in (participants_fn.call() as PackedStringArray):  # perf-lint: allow dynamic_call the game's participants hook
		out[key] = pose_fn.call(key) as Transform3D  # perf-lint: allow dynamic_call the game's pose hook
	return out


# --- The camera ------------------------------------------------------------------

## Where a viewer's camera is, this tick.
##
## Returns a [Transform3D] and touches nothing. A game assigns it to its own rig, which
## is the only arrangement that works for a 3D camera, a 2D one and a replay viewer at
## the same time.
func camera_of(key: String) -> Transform3D:
	var v: GSSpectatorView = _views.get(key, null)
	if v == null or not v.is_watching():
		return Transform3D.IDENTITY

	match v.mode:
		GSSpectatorView.Mode.ROAMING:
			return Transform3D(v.free_basis, v.free_position)

		GSSpectatorView.Mode.FIXED:
			if fixed_cameras.is_empty():
				return Transform3D.IDENTITY
			return fixed_cameras[posmod(v.fixed_index, fixed_cameras.size())]

		GSSpectatorView.Mode.DEATH_CAM:
			# Fixed on where they fell, looking at whoever did it. A death camera that
			# follows a corpse goes into the floor with it.
			var look := v.death_position + Vector3.UP * 2.0
			var at := v.death_position
			var killer_found := false
			if v.killer != "":
				var killer_pose := _pose_of(v.killer)
				killer_found = _pose_found
				if killer_found:
					at = killer_pose.origin
			var pivot := v.death_position + Vector3.UP * DEATH_PIVOT_HEIGHT
			# A killer standing over the body is the other half: the eye 2 m up is above
			# their head, looking down at their feet (the footage's point-blank deaths), so
			# the camera stands back then too.
			var flat := Vector2(at.x - v.death_position.x, at.z - v.death_position.z)
			var near := killer_found and flat.length_squared() < DEATH_NEAR_DISTANCE * DEATH_NEAR_DISTANCE
			if v.killer != "" and _stand_back(key, v.death_position, pivot, look, at, near):
				# A killer behind a wall is a frame of the wall, so the camera stands back on the open side and looks at
				# the body. Only this point goes through the viewer's probe: one eased toward two places a frame stays at the nearer.
				var away := v.death_position - at
				away.y = 0.0
				away = away.normalized() if away.length_squared() > 0.0001 else Vector3.BACK
				# Away from the killer is the first choice, not the only one: a body against a
				# wall on that side pulled the eye to the wall and looked at its face.
				away = _back.choose(camera_world, camera_mask, key, v.death_position, pivot, away, DEATH_BACK_DISTANCE, DEATH_BACK_HEIGHT)
				var back := _clear_of_level(key, pivot, v.death_position + away * DEATH_BACK_DISTANCE + Vector3.UP * DEATH_BACK_HEIGHT)
				return GSSpectatorBackDirection.looking_from(back, v.death_position + Vector3.UP * 0.5)
			look = _clear_of_level(key, pivot, look)
			return GSSpectatorBackDirection.looking_from(look, at)

		GSSpectatorView.Mode.FIRST_PERSON, GSSpectatorView.Mode.FREEZE_CAM:
			var got := _pose_of(v.target)
			if not _pose_found:
				return Transform3D.IDENTITY
			return got

		GSSpectatorView.Mode.CHASE:
			var pose := _pose_of(v.target)
			if not _pose_found:
				return Transform3D.IDENTITY
			var back := pose.basis.z.normalized() * rules.chase_distance
			var up := Vector3.UP * rules.chase_height
			return Transform3D(pose.basis, _clear_of_level(key, pose.origin, pose.origin + back + up))

		_:
			return Transform3D.IDENTITY


## Whether the death camera stands back from the body: when the killer is [param near] it
## (the eye over the body would be over their head), or when the level stands between the
## camera and the killer at [param killer] (only with a [member camera_world]); the camera is
## [param look] pulled toward [param pivot] until clear, by a sweep that leaves the probe alone.
## Decided on the first frame of a death and kept for it ([member _death_framing]), so a killer
## stepping in and out of reach does not cut the camera between two places.
func _stand_back(key: String, death: Vector3, pivot: Vector3, look: Vector3, killer: Vector3, near: bool) -> bool:
	if _death_framing.has(key):
		var framed: Array = _death_framing[key]  # perf-lint: allow untyped_array a [Vector3, bool] pair, read once per frame of a death cam
		if (framed[0] as Vector3).is_equal_approx(death):
			return bool(framed[1])
	if camera_world == null:
		return near  # Nothing to cast against, and nothing kept: a level set later is asked.
	var hidden := near
	if not hidden:
		var space := camera_world.direct_space_state  # perf-lint: allow singleton_lookup once per death, cached in _death_framing
		var from := pivot + (look - pivot).normalized() * GSCameraProbe.clear_length(space, pivot, look, 0.23, camera_mask)  # 0.23: the probe's radius and skin
		if space != null and from.distance_squared_to(killer) > 0.01:
			var ray := PhysicsRayQueryParameters3D.create(from, killer, camera_mask)  # perf-lint: allow alloc once per death, cached in _death_framing
			hidden = not space.intersect_ray(ray).is_empty()
	_death_framing[key] = [death, hidden]  # perf-lint: allow alloc once per death, then the cached answer above
	return hidden


## [param wanted] pulled toward [param pivot] until it is clear of the level, when there
## is a [member camera_world]; [param wanted] itself otherwise.
func _clear_of_level(key: String, pivot: Vector3, wanted: Vector3) -> Vector3:
	if camera_world == null:
		return wanted
	var probe: GSCameraProbe = _probes.get(key, null)
	if probe == null:
		probe = GSCameraProbe.new(camera_world, camera_mask)
		_probes[key] = probe
	probe.world = camera_world
	probe.collision_mask = camera_mask
	return probe.clip_view(pivot, Transform3D(Basis.IDENTITY, wanted)).origin


## The same answer for a game on the XZ plane: a position and a facing angle.
func camera_2d_of(key: String) -> Array:
	var t := camera_of(key)
	var forward := -t.basis.z
	return [Vector2(t.origin.x, t.origin.z), atan2(forward.x, forward.z)]


## A pose, through the delay if there is one; [member _pose_found] says whether there was one.
func _pose_of(key: String) -> Transform3D:
	_pose_found = false
	if key == "":
		return Transform3D.IDENTITY
	if rules.delay_ticks > 0:
		var sampled := history.sample_pose(_tick, rules.delay_ticks, key)
		_pose_found = history.found
		return sampled
	if not pose_fn.is_valid():
		return Transform3D.IDENTITY
	_pose_found = true
	return pose_fn.call(key) as Transform3D  # perf-lint: allow dynamic_call the game's pose hook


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
