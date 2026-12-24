class_name GSSpectatorBackDirection
extends RefCounted

## Which way a death camera stands back from a body: straight from the killer when the whole distance is clear, else the first clear
## direction turned 45, 90, 135 or 180 degrees either way, else the roomiest. Decided on a death's first frame and kept, so the camera
## does not swing. Split from [GSSpectatorManager] to keep that file under its size budget.

## The turns from "away from the killer" tried, in order (radians): straight, then 45 degrees
## either way, 90, 135 and straight at the killer last.
const TURNS: Array[float] = [0.0, PI / 4.0, -PI / 4.0, PI / 2.0, -PI / 2.0, PI * 0.75, -PI * 0.75, PI]

## Where [method eye_offset] tries to stand, as shares of the height asked for: a ceiling low enough
## to block every direction at full height is what these are for.
const HEIGHT_SHARES: Array[float] = [1.0, 0.55, 0.22]
## Metres from the body under which a kept choice is looked at again, once.
const MIN_STAND_OFF := 1.2
## Metres a new choice has to gain before the camera cuts to it.
const RECUT_GAIN := 0.3

## Per viewer, for the body camera: the death chosen for, the eye's offset from the body, and
## whether its one second look is spent.
var _body_death: Dictionary[String, Vector3] = {}
var _offset: Dictionary[String, Vector3] = {}
var _recut: Dictionary[String, bool] = {}
## The stand-off [method _search] found, metres.
var _room := 0.0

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


## The eye's offset from [param body] for the body camera: the first height, then the first turn,
## whose whole line from [param pivot] is clear, else the one leaving the eye furthest from the
## body. Kept for the death, and chosen again at most once, when a falling body has carried the
## kept one to within [constant MIN_STAND_OFF] of it.
func eye_offset(space: PhysicsDirectSpaceState3D, mask: int, key: String, death: Vector3, body: Vector3,
		pivot: Vector3, away: Vector3, distance: float, height: float) -> Vector3:
	if _body_death.has(key) and _body_death[key].is_equal_approx(death):
		var kept := _offset[key]
		if _recut[key]:
			return kept
		var had := _stand_off(space, mask, body, pivot, body + kept)
		if had >= MIN_STAND_OFF:
			return kept
		_recut[key] = true
		var better := _search(space, mask, body, pivot, away, distance, height)
		if _room >= had + RECUT_GAIN:
			_offset[key] = better
		return _offset[key]
	_body_death[key] = death
	_offset[key] = _search(space, mask, body, pivot, away, distance, height)
	_recut[key] = false
	return _offset[key]


func _search(space: PhysicsDirectSpaceState3D, mask: int, body: Vector3, pivot: Vector3, away: Vector3,
		distance: float, height: float) -> Vector3:
	var chosen := away * distance + Vector3.UP * height
	_room = -1.0
	for share: float in HEIGHT_SHARES:
		for turn: float in TURNS:
			var offset := away.rotated(Vector3.UP, turn) * distance + Vector3.UP * (height * share)
			var eye := body + offset
			var reach := GSCameraProbe.clear_length(space, pivot, eye, 0.23, mask)  # 0.23: the probe's radius and skin
			var room := body.distance_to(pivot + (eye - pivot).normalized() * reach)
			if reach >= pivot.distance_to(eye) - 0.001:
				_room = room
				return offset
			if room > _room + 0.001:
				_room = room
				chosen = offset
	return chosen


## How far from [param body] an eye wanted at [param eye] ends up once the level has pulled it in.
func _stand_off(space: PhysicsDirectSpaceState3D, mask: int, body: Vector3, pivot: Vector3, eye: Vector3) -> float:
	var reach := GSCameraProbe.clear_length(space, pivot, eye, 0.23, mask)  # 0.23: the probe's radius and skin
	return body.distance_to(pivot + (eye - pivot).normalized() * reach)


func forget(key: String) -> void:
	_body_death.erase(key)
	_offset.erase(key)
	_recut.erase(key)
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
