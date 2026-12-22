class_name GSSpectatorBackDirection
extends RefCounted

## Which way a death camera stands back from a body: straight away from the killer when the level
## leaves the whole distance clear there, else the first of the directions turned 45, 90, 135 and
## 180 degrees to either side that does, else the one with the most room.
##
## Decided on the first frame of a death and kept for it, so the camera does not swing between
## two places. Split from [GSSpectatorManager] to keep that file under its size budget.

## The turns from "away from the killer" tried, in order (radians): straight, then 45 degrees
## either way, 90, 135 and straight at the killer last.
const TURNS: Array[float] = [0.0, PI / 4.0, -PI / 4.0, PI / 2.0, -PI / 2.0, PI * 0.75, -PI * 0.75, PI]

## Per viewer: the death position the direction was chosen for, and the direction (a unit vector
## across the floor).
var _death: Dictionary = {}
var _dir: Dictionary = {}


## [param away] itself when [param world] is null; otherwise the direction chosen for this death.
## [param pivot] is where the eye is pulled toward, [param distance] and [param height] where it
## would stand, [param mask] the level's collision layers.
func choose(world: World3D, mask: int, key: String, death: Vector3, pivot: Vector3, away: Vector3,
		distance: float, height: float) -> Vector3:
	if world == null:
		return away
	if _death.has(key) and (_death[key] as Vector3).is_equal_approx(death):
		return _dir[key] as Vector3
	var space := world.direct_space_state  # perf-lint: allow singleton_lookup once per death, cached below
	var chosen := away
	var most := -1.0
	for turn: float in TURNS:
		var dir := away.rotated(Vector3.UP, turn)
		var eye := death + dir * distance + Vector3.UP * height
		var room := GSCameraProbe.clear_length(space, pivot, eye, 0.23, mask) / maxf(pivot.distance_to(eye), 0.001)  # 0.23: the probe's radius and skin
		if room > most + 0.001:
			most = room
			chosen = dir
		if room > 0.999:
			break
	_death[key] = death
	_dir[key] = chosen
	return chosen


func forget(key: String) -> void:
	_death.erase(key)
	_dir.erase(key)


## A camera at [param from] looking at [param at]; level when the two are one point.
static func looking_from(from: Vector3, at: Vector3) -> Transform3D:
	var dir := at - from
	if dir.length_squared() < 0.0001:
		return Transform3D(Basis.IDENTITY, from)
	var t := Transform3D(Basis.IDENTITY, from)
	# looking_at with a near-vertical direction produces a degenerate basis, which draws
	# a camera pointing at nothing and reads as the world having vanished.
	var up := Vector3.UP
	if absf(dir.normalized().dot(up)) > 0.999:
		up = Vector3.FORWARD
	return t.looking_at(at, up)
