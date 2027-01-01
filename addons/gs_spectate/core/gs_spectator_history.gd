class_name GSSpectatorHistory
extends RefCounted

## A bounded ring of where everybody was, so a camera can look at the past.
##
## [b]This exists for one reason: a spectator watching live is an intelligence feed.[/b]
## A player on a second machine, a streamer's chat, a team-mate who died first — all of
## them see what the living cannot, and the answer every competitive game reached is the
## same one: delay the feed. A broadcast relay's default is ninety seconds; a competitive server's
## is a few. Either way the camera samples a tick in the past and nothing else in the
## addon has to know that it did.
##
## [b]Bounded, and the bound is checked.[/b] A history that grows with the round is a
## memory leak with a plausible name, and this family has already shipped a recorder
## with no ceiling — GameSpice Timer's [code]max_replay_seconds[/code] was a documented
## setting that nothing read, which on a server is a player idling in a run for hours.

## Whether the last [method sample_pose] found its key.
var found: bool = false

## gs-sim's [code]GSSimSpectateHistory[/code], which keeps the frames; null without it, and then nothing is found.
var _ring: Object = null

var _capacity: int = 128


func _init(p_capacity: int = 128) -> void:
	_ring = GSNativeHooks.make(&"GSSimSpectateHistory", "spectators are not moved and there is no delay")
	set_capacity(p_capacity)


# hot-script: hook for scripts; Rust keeps the history. Per-tick work here: WRITE IT IN RUST.
func capacity() -> int:
	return _capacity


# native-twin: GSSimSpectateHistory.set_capacity
func set_capacity(n: int) -> void:
	_capacity = maxi(n, 2)
	if _ring != null:
		_ring.set_capacity(_capacity)


func size() -> int:
	return _ring.size() if _ring != null else 0


func clear() -> void:
	if _ring != null:
		_ring.clear()


## Record where everybody is on one tick.
# native-twin: GSSimSpectateHistory.record
func record(tick: int, poses: Dictionary) -> void:
	if _ring != null:
		_ring.record(tick, poses)  # perf-lint: allow dynamic_call (gs-sim is asked by name)


## Record [param keys] on one tick, each where [param pose] ([code](key: String) -> Transform3D[/code]) says.
# native-twin: GSSimSpectateHistory.record_from
func record_from(tick: int, keys: PackedStringArray, pose: Callable) -> void:
	if _ring != null:
		_ring.record_from(tick, keys, pose)  # perf-lint: allow dynamic_call (gs-sim is asked by name)


## Where somebody was, [param delay] ticks before [param tick].
##
## Returns the newest frame at or before the wanted tick, and [code]false[/code] in the
## second slot when there is no history for them at all — which a caller must branch on
## rather than drawing a camera at the origin. A spectator camera at the world origin
## looking down the X axis is the "sky in every direction" screenshot this family has
## already spent three days on.
func sample(tick: int, delay: int, key: String) -> Array:
	var pose := sample_pose(tick, delay, key)
	return [pose, found]  # perf-lint: allow alloc the [pose, found] API shape; per-tick callers use sample_pose


## [method sample] without the pair: the pose, or [constant Transform3D.IDENTITY] with
## [member found] false.
func sample_pose(tick: int, delay: int, key: String) -> Transform3D:
	var pose: Variant = _ring.sample(tick, delay, key) if _ring != null else null  # perf-lint: allow dynamic_call (gs-sim is asked by name)
	found = pose != null
	return pose if found else Transform3D.IDENTITY


func describe() -> Dictionary:
	return {"frames": size(), "capacity": _capacity}
