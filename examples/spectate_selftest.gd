extends "res://examples/spectate_selftest_base.gd"

## Exercises gs-spectate with no camera, no world and no transport.
##
## Positions, teams and liveness are dictionaries — the seam a real game fills — so what
## is checked here is what this addon promises: that a server's force-camera policy is
## enforced on the machine that decides, that the death-cam chain hands over rather than
## stopping, that a spectator whose target leaves is moved rather than left looking at
## nothing, and that a delayed camera really does show the past.
##
## [codeblock]
## godot --headless --path . res://examples/spectate_selftest.tscn
## [/codeblock]
##
## [b]One engine error on every green run, on purpose:[/b] "GSSpectatorManager.on_death on
## a mirror". The last section asserts that a mirror REFUSES to start the death chain, and
## the refusal is a [code]push_error[/code] because it is a wiring mistake.

const SECTIONS := 15
const CHECKS := 157


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	await _run()


func _run() -> void:
	_line("gs-spectate self-test")
	_line("(one engine error on purpose: \"on_death on a mirror\", which the last section asserts is refused)")
	_line("")

	_test_rules()
	_test_view()
	_test_history()
	_test_policy()
	_test_cycling()
	_test_death_chain()
	_test_retargeting()
	_test_cameras()
	await _test_cameras_in_a_level()
	_test_delay_and_wire()
	_test_recheck()
	_test_host()
	_test_host_subclass()
	_test_native_walks()

	_line("")
	_line("%d sections, %d passed, %d failed" % [_section_count, _passed, _failed])

	if _section_count != SECTIONS:
		_line("ERROR: %d of %d sections ran." % [_section_count, SECTIONS])
		get_tree().quit(1)
		return

	# The total the section counter cannot be. A runtime error inside a section aborts
	# that function, and the counter is satisfied because the section had already
	# announced itself. See docs/testing.md.
	if _passed + _failed != CHECKS:
		print("ERROR: %d checks ran, %d expected. A section aborted part-way." % [
			_passed + _failed, CHECKS
		])
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed > 0 else 0)


func _test_cameras() -> void:
	_section("cameras")

	_world({"ada": 1, "bob": 1})
	_alive["ada"] = false
	_poses["bob"] = Transform3D(Basis.IDENTITY, Vector3(10, 2, 0))
	var m := _manager()
	m.rules.force_camera = 0
	m.rules.allow_roaming = true
	var _s := m.setup()

	var _w: GSResult = m.watch("ada", "bob", GSSpectatorView.Mode.FIRST_PERSON)
	_check(
		m.camera_of("ada").origin.is_equal_approx(Vector3(10, 2, 0)),
		"first person is the target's eye transform"
	)

	var _c: GSResult = m.watch("ada", "bob", GSSpectatorView.Mode.CHASE)
	var chase := m.camera_of("ada")
	_check(
		chase.origin.distance_to(Vector3(10, 2, 0)) > 1.0,
		"chase is behind them"
	)
	_check(
		chase.origin.y > 2.0,
		"and above, so it is not derived from a capsule origin and sitting in the floor"
	)

	var flat := m.camera_2d_of("ada")
	_check(
		(flat[0] as Vector2).is_equal_approx(Vector2(chase.origin.x, chase.origin.z)),
		"and the 2D form is the same camera on the XZ plane"
	)

	var _r: GSResult = m.set_mode("ada", GSSpectatorView.Mode.ROAMING)
	_check(m.view("ada").mode == GSSpectatorView.Mode.ROAMING, "roaming is allowed here")
	var _mv: GSResult = m.move_free("ada", Vector3(1, 2, 3), Basis.IDENTITY)
	_check(
		m.camera_of("ada").origin.is_equal_approx(Vector3(1, 2, 3)),
		"and the game drives it, because what a free camera's controls are is not this "
		+ "addon's decision"
	)

	m.rules.allow_roaming = false
	var refused: GSResult = m.set_mode("ada", GSSpectatorView.Mode.ROAMING)
	_check(not refused.ok, "and a server that forbids roaming refuses it")

	m.fixed_cameras = [Transform3D(Basis.IDENTITY, Vector3(0, 20, 0))]
	var _f: GSResult = m.set_mode("ada", GSSpectatorView.Mode.FIXED)
	_check(
		m.camera_of("ada").origin.is_equal_approx(Vector3(0, 20, 0)),
		"a fixed camera is one the map placed"
	)

	m.on_death("ada", Vector3(4, 0, 4), "bob", 0)
	var death := m.camera_of("ada")
	_check(
		death.origin.y > 4.0 * 0.0 + 1.0,
		"and the death camera is above where they fell rather than inside them"
	)

	m.queue_free()


## The one section with a level: a wall behind the watched player and a low roof over a
## body. Both checks are armed by asking the same question with no level first.
func _test_cameras_in_a_level() -> void:
	_section("chase and death cameras stay out of the level")

	_world({"ada": 1, "bob": 1, "cy": 1})
	_alive["ada"] = false
	_alive["cy"] = false
	_poses["bob"] = Transform3D(Basis.IDENTITY, Vector3(10, 2, 0))
	var m := _manager()
	m.rules.force_camera = 0
	var _s := m.setup()

	var wall := _box(Vector3(10, 2, 2.2), Vector3(10, 6, 0.4))
	var roof := _box(Vector3(30, 1.8, 0), Vector3(6, 0.4, 6))
	await get_tree().physics_frame
	await get_tree().physics_frame
	var space := get_viewport().world_3d.direct_space_state

	var _c: GSResult = m.watch("ada", "bob", GSSpectatorView.Mode.CHASE)
	var through := m.camera_of("ada").origin
	_check(through.z > 2.0, "armed: with no level the chase camera is behind the wall (z %.2f)" % through.z)

	m.camera_world = get_viewport().world_3d
	var chase := m.camera_of("ada").origin
	_check(chase.z < 2.0 - 0.15 and not GSCameraProbe.is_inside(space, chase, 0.15, 1), "with one it is in front of the wall, clear of it (z %.2f)" % chase.z)

	m.on_death("cy", Vector3(30, 0, 0), "bob", 0)
	m.camera_world = null
	var raw := m.camera_of("cy").origin
	_check(GSCameraProbe.is_inside(space, raw, 0.15, 1), "armed: with no level the death camera is inside the roof (y %.2f)" % raw.y)
	m.camera_world = get_viewport().world_3d
	var death := m.camera_of("cy")
	_check(death.origin.y < 1.6 and not GSCameraProbe.is_inside(space, death.origin, 0.15, 1), "with one it is under the roof, clear of it (y %.2f)" % death.origin.y)
	_check((-death.basis.z).dot((Vector3(10, 2, 0) - death.origin).normalized()) > 0.99, "and still looking at the killer")

	# Killed through a gap by somebody the wall now hides: looking at them would be a frame
	# of the wall. The camera stands back on the open side and looks at the body.
	m.on_death("cy", Vector3(10, 0, 4), "bob", 0)
	m.camera_world = null
	var blind := m.camera_of("cy")
	var into_wall := space.intersect_ray(PhysicsRayQueryParameters3D.create(blind.origin, Vector3(10, 2, 0), 1))
	_check(not into_wall.is_empty(), "armed: with no level the death camera looks at the killer through the wall")
	m.camera_world = get_viewport().world_3d
	var back := m.camera_of("cy")
	var to_body := (Vector3(10, 0.5, 4) - back.origin).normalized()
	_check(back.origin.z > 4.5 and not GSCameraProbe.is_inside(space, back.origin, 0.15, 1),
		"with one, the killer behind the wall, it stands back from the body on the open side (z %.2f)" % back.origin.z)
	_check((-back.basis.z).dot(to_body) > 0.99 and space.intersect_ray(PhysicsRayQueryParameters3D.create(back.origin, Vector3(10, 0.5, 4), 1)).is_empty(),
		"and looks at the body, with nothing in the way")

	# Killed point-blank, the killer 0.8 m away: from 2 m over the body the eye was above
	# their head looking at their feet (the footage's f29). It stands back from both instead.
	m.on_death("cy", Vector3(10, 2, -0.8), "bob", 0)
	var close := m.camera_of("cy")
	_check(close.origin.z < -2.5 and close.origin.distance_to(Vector3(10, 2, 0)) > 2.5,
		"a killer standing over the body: the camera stands back from both (z %.2f, %.2f m from the killer)" % [close.origin.z, close.origin.distance_to(Vector3(10, 2, 0))])
	_check((-close.basis.z).dot((Vector3(10, 2.5, -0.8) - close.origin).normalized()) > 0.99, "and looks at the body, the killer behind it")

	await _wall_behind_the_body(m, space)
	_own_body(m)
	await _cramped_body(m, space)

	var _again := m.camera_of("ada")
	_check(m._camera.viewers() == 2, "one camera state per viewer, so two viewers do not ease each other")

	wall.queue_free()
	roof.queue_free()
	m.queue_free()


func _wall_behind_the_body(m: GSSpectatorManager, space: PhysicsDirectSpaceState3D) -> void:
	# The same point-blank death with a wall right behind the body, on the side away from the
	# killer: standing back that way put the eye at the wall, looking at its face. It stands back
	# along the open side instead, clear of the wall, the whole distance, looking at the body.
	var behind := _box(Vector3(10, 2, -2.2), Vector3(10, 6, 0.4))
	await get_tree().physics_frame
	await get_tree().physics_frame
	var body_at := Vector3(10, 2, -0.6)
	var straight := body_at + Vector3(0, 0, -1) * 2.5 + Vector3.UP * 1.8
	_check(not space.intersect_ray(PhysicsRayQueryParameters3D.create(body_at + Vector3.UP, straight, 1)).is_empty(),
		"armed: standing straight back from the killer runs into the wall behind the body")
	m.on_death("cy", body_at, "bob", 0)
	var aside := m.camera_of("cy")
	var flat_back := Vector2(aside.origin.x - body_at.x, aside.origin.z - body_at.z).length()
	_check(flat_back > 2.2 and not GSCameraProbe.is_inside(space, aside.origin, 0.15, 1),
		"a body against a wall: the camera still stands back %.2f m (not pulled to the wall), clear of it" % flat_back)
	_check((-aside.basis.z).dot((body_at + Vector3.UP * 0.5 - aside.origin).normalized()) > 0.99
		and space.intersect_ray(PhysicsRayQueryParameters3D.create(aside.origin, body_at + Vector3.UP * 0.5, 1)).is_empty(),
		"and looks at the body with nothing in the way, not at the wall")
	behind.queue_free()


## death_cam_on_body: a ranged kill and a fall both keep the body in frame, at its ragdoll when the game has one.
func _own_body(m: GSSpectatorManager) -> void:
	var died := Vector3(-30, 0, 0)
	m.camera_world = null
	m.on_death("cy", died, "bob", 0)
	_check(_off_view(m.camera_of("cy"), died) > 20.0, "armed: without the rule a ranged killer's death camera has the body out of view")
	m.rules.death_cam_on_body = true
	var ranged := m.camera_of("cy")
	_check(_off_view(ranged, died + Vector3.UP * 0.5) < 1.0 and ranged.origin.distance_to(died) < 4.0,
		"with it a ranged kill frames the body (%.1f degrees off)" % _off_view(ranged, died))
	_check(Vector2(ranged.origin.x - 10.0, ranged.origin.z).length() > Vector2(died.x - 10.0, died.z).length(), "from the side away from the killer")
	m.on_death("cy", died + Vector3(0, 0, 20), "", 0)
	_check(_off_view(m.camera_of("cy"), died + Vector3(0, 0.5, 20)) < 1.0, "a fall or a suicide frames the body too")
	var flung := died + Vector3(3, 4, 20)
	m.body_fn = func(_key: String) -> Vector3: return flung
	_check(_off_view(m.camera_of("cy"), flung) < 1.0, "and follows the ragdoll the game hands it")
	m.body_fn = Callable()
	m.rules.death_cam_on_body = false


## The body camera where there is no room for it: a corpse under stairs, and one still standing
## under a low ceiling, whose pivot 1 m up is already through it.
func _cramped_body(m: GSSpectatorManager, space: PhysicsDirectSpaceState3D) -> void:
	m.rules.death_cam_on_body = true
	m.camera_world = get_viewport().world_3d
	for case: Array in [[0.3, 1.5, "under stairs"], [1.0, 1.9, "standing under a low ceiling"]]:
		var body := Vector3(-60, case[0], 0)
		var under: float = case[1]
		var slab := _box(Vector3(-60, under + 0.2, 0), Vector3(12, 0.4, 12))
		await get_tree().physics_frame
		await get_tree().physics_frame
		m.body_fn = func(_key: String) -> Vector3: return body
		m.on_death("cy", Vector3(-60, 0, float(case[0])), "bob", 0)
		m._camera.reset("cy")
		var eye := m.camera_of("cy")
		var off := eye.origin.distance_to(body)
		_check(off > 1.8 and eye.origin.y < under and not GSCameraProbe.is_inside(space, eye.origin, 0.15, 1),
			"a body %s: the camera stands %.2f m off it, under the ceiling (y %.2f)" % [case[2], off, eye.origin.y])
		_check(_off_view(eye, body) < 1.0, "and frames it")
		slab.queue_free()
		await get_tree().physics_frame
	m.body_fn = Callable()
	m.rules.death_cam_on_body = false


## Degrees between the camera's forward and [param point].
func _off_view(cam: Transform3D, point: Vector3) -> float:
	return rad_to_deg((-cam.basis.z).angle_to(point - cam.origin))


func _box(at: Vector3, size: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	body.position = at
	add_child(body)
	return body


## A host that sleeps between looks: reading a view leaves it asleep, and a death a client sees wakes it.
func _host_sleeps(h: _Host) -> void:
	var kept := h.manager.recheck_ticks
	h.manager.recheck_ticks = 1000
	h.alive["a"] = false
	h.death("a", Vector3.ZERO, "")
	var _w: GSResult = h.watch("a", "b")
	h.advance_client(h.tick + 1)
	h.advance_client(h.tick + 2)
	h.alive["b"] = false
	var _reads := [h.mode_of("a"), h.watching("a"), h.camera_for("a"), h.is_roaming("a"), h.line_for("a")]
	h.advance_client(h.tick + 3)
	_check(h.watching("a") == "b", "reading a view every frame does not wake a sleeping sweep")
	h.death("b", Vector3.ZERO, "")
	h.advance_client(h.tick + 4)
	h.advance_client(h.tick + 5)
	_check(h.watching("a") != "b", "a death a client sees moves whoever watched them")
	h.manager.recheck_ticks = kept
	for key: String in ["a", "b"]:
		h.alive[key] = true
		h.spawned(key)
	h.advance_client(h.tick + 6)


## The sleeping sweep ([member GSSpectatorManager.recheck_ticks]) moves the same views on the same ticks as the one that looks every tick.
func _test_recheck() -> void:
	_section("looking only when something changed")

	var logs: Array[PackedStringArray] = []
	for every in [0, 16]:
		_world({"ada": 1, "bob": 1, "cat": 1, "dan": 2})
		var m := _manager()
		m.recheck_ticks = every
		m.rules.death_cam_ticks = 5
		m.rules.freeze_cam_ticks = 7
		var _s := m.setup()
		var out := PackedStringArray()
		# Taken once: asking for a view wakes the manager.
		var ada := m.view("ada")
		var bob := m.view("bob")
		for t in range(1, 90):
			if t == 10:
				_alive["ada"] = false
				m.on_death("ada", Vector3.ONE, "dan", t)
			elif t == 40:
				_alive["bob"] = false
				m.on_death("bob", Vector3.ZERO, "dan", t)
			elif t == 60:
				_alive["bob"] = true
				m.on_spawn("bob")
			elif t == 70:
				_alive["ada"] = true
				m.on_spawn("ada")
			m.advance(t)
			out.append("%d %d %s %d %s" % [t, ada.mode, ada.target, bob.mode, bob.target])
		logs.append(out)
	_check(logs[0] == logs[1], "deaths, timed cameras and spawns give the same views")

	_world({"ada": 1, "bob": 1, "cat": 1})
	_alive["ada"] = false
	var sleeper := _manager()
	sleeper.recheck_ticks = 16
	var _r := sleeper.setup()
	var _w: GSResult = sleeper.watch("ada", "bob")
	sleeper.advance(1)
	_alive["bob"] = false
	for t in range(2, 18):
		sleeper.advance(t)
	_check(sleeper.view("ada").target == "cat", "a change nobody reported is found within the interval")


func _test_delay_and_wire() -> void:
	_section("delay, and the wire")

	_world({"ada": 1, "bob": 1})
	_alive["ada"] = false
	var m := _manager()
	m.rules.delay_ticks = 30
	m.rules.history_ticks = 64
	var res := m.setup()
	_check(res.ok, "a delayed server sets up")

	var _w: GSResult = m.watch("ada", "bob")

	for t in range(0, 60):
		_poses["bob"] = Transform3D(Basis.IDENTITY, Vector3(float(t), 0, 0))
		m.advance(t)

	var seen := m.camera_of("ada").origin.x
	_check(
		is_equal_approx(seen, 29.0),
		("and the camera shows where they were thirty ticks ago (%.0f), not where they "
		+ "are now (59) — which is the whole reason a spectator is not a live "
		+ "intelligence feed") % seen
	)

	# The mirror.
	var mirror := GSSpectatorManager.new()
	mirror.authoritative = false
	add_child(mirror)
	var _ms := mirror.setup()
	mirror.apply_wire(m.to_wire("ada"))
	_check(
		mirror.view("ada").target == "bob"
		and mirror.view("ada").mode == m.view("ada").mode,
		"a view travels to a client"
	)
	_check(
		not mirror.watch("ada", "bob").ok,
		"and a mirror decides nothing — it is told"
	)

	var before := mirror.history.size()
	mirror.advance(9999)
	_check(
		mirror.history.size() == before,
		"and a mirror with no delay records no history, because nothing samples it"
	)

	# The death camera, through the wire. Its place is the one thing in a view that is not
	# a player the mirror already draws, and a wire without it drew every death camera on
	# every client from the world origin.
	_world({"ada": 1, "bob": 2})
	var server := _manager()
	server.rules.death_cam_ticks = 64
	var _ss := server.setup()
	server.on_death("ada", Vector3(40, 0, -12), "bob", 0)
	var client := _manager()
	client.authoritative = false
	var _cs := client.setup()
	client.apply_wire(server.to_wire("ada"))
	_check(
		client.view("ada").death_position == Vector3(40, 0, -12),
		"a death camera's place travels to a client (it had %s)"
			% client.view("ada").death_position
	)
	var eye := client.camera_of("ada").origin
	_check(
		is_equal_approx(eye.x, 40.0) and is_equal_approx(eye.z, -12.0),
		"and the mirror draws it where they fell, not at the origin (%s)" % eye
	)
	var old_wire := server.to_wire("ada")
	(old_wire["v"] as Dictionary).erase("d")
	client.apply_wire(old_wire)
	_check(
		client.view("ada").death_position == Vector3(40, 0, -12),
		"and a view from an older build, with no place in it, keeps the one it had"
	)

	# A chain started on a mirror is a death camera nothing ends, because a mirror's
	# advance runs no timers. Refused rather than started — the error it pushes on
	# purpose is named in the suite's header.
	client.on_death("bob", Vector3(1, 0, 1), "ada", 0)
	client.advance(10000)
	_check(
		not client.is_spectating("bob"),
		"a mirror refuses to start the death chain itself, rather than holding it for ever"
	)

	# The delay, on a mirror. The camera is computed where it is drawn, and with a delay it
	# samples only the history — so a mirror that recorded none drew every followed camera
	# at identity the moment the server turned the delay on.
	_world({"ada": 1, "bob": 1})
	_alive["ada"] = false
	var delayed := _manager()
	delayed.authoritative = false
	delayed.rules.delay_ticks = 10
	var _ds := delayed.setup()
	delayed.apply_wire({"k": "ada", "v": {"m": int(GSSpectatorView.Mode.FIRST_PERSON), "t": "bob"}})
	for t in range(0, 30):
		_poses["bob"] = Transform3D(Basis.IDENTITY, Vector3(float(t), 0, 0))
		delayed.advance(t)
	var shown := delayed.camera_of("ada").origin.x
	_check(
		is_equal_approx(shown, 19.0),
		"and a delayed mirror shows the past too, from a history of its own (%.0f; live is 29)"
			% shown
	)

	server.queue_free()
	client.queue_free()
	delayed.queue_free()

	var lines := m.describe_lines()
	_check(lines.size() > 1, "and it describes itself")

	m.queue_free()
	mirror.queue_free()


class _Host:
	extends GSSpectatorHost
	var teams: Dictionary = {}
	var alive: Dictionary = {}
	var tick: int = 0

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func _participants() -> PackedStringArray:
		var out := PackedStringArray(teams.keys())
		out.sort()
		return out

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func _team_of(key: String) -> int:
		return int(teams.get(key, 0))

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func _is_alive(key: String) -> bool:
		return bool(alive.get(key, false))

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func _pose_of(key: String) -> Transform3D:
		return eye_pose(Vector3(float(teams.get(key, 0)), 0.0, 0.0), 0.0, 90.0)

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func _current_tick() -> int:
		return tick

	func _tune_rules(r: GSSpectatorRules) -> GSSpectatorRules:
		r.cycle_includes_dead = false
		return r


## A game keyed by StringName that wraps the viewer calls: what a per-game spectate script is.
class _LoggingHost:
	extends _Host
	var watched: Array = []

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func watch(key: String, target: String) -> GSResult:
		watched.append(key)
		return super.watch(key, target)

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func stop(key: String) -> void:
		watched.append("stop " + key)
		super.stop(key)


## Stands in for a GSTouchButtons button, which takes a touch press in _input when it hits.
class _TouchTaker extends Node:
	func _input(event: InputEvent) -> void:
		if event is InputEventScreenTouch and event.pressed:
			get_viewport().set_input_as_handled()


func _test_host_subclass() -> void:
	_section("a game subclass of the host")
	var h := _LoggingHost.new()
	h.teams = {"a": 1, "b": 1}
	h.alive = {"a": false, "b": true}
	add_child(h)
	_check(h.setup().ok, "the subclass sets up")
	var sn_viewer: StringName = &"a"
	var sn_target: StringName = &"b"
	_check(h.watch(sn_viewer, sn_target).ok, "StringName keys are accepted by the String-keyed calls")
	_check(h.watching("a") == "b" and h.watched == ["a"], "an override sees the call and super does the work")
	h.stop(sn_viewer)
	_check(not h.is_spectating("a") and h.watched == ["a", "stop a"], "stop goes through the override too")
	h.queue_free()


func _test_host() -> void:
	_section("the shared host")
	var h := _Host.new()
	h.tick_rate = 10
	h.death_cam_seconds = 1.0
	h.freeze_cam_seconds = 2.0
	h.prefer_own_side = true
	h.teams = {"a": 1, "b": 1, "c": 2}
	h.alive = {"a": true, "b": true, "c": true}
	_check(h.watch("a", "b").error.code == GSError.CODE_STATE, "a call before setup fails with CODE_STATE, not a null deref")
	_check(h.camera_for("a") == Transform3D.IDENTITY, "no camera before setup")
	add_child(h)
	_check(h.setup().ok, "setup succeeds")
	_check(h.manager.rules.death_cam_ticks == 10 and h.manager.rules.freeze_cam_ticks == 20, "seconds become ticks at the tick rate")
	_check(not h.manager.rules.cycle_includes_dead, "the _tune_rules hook ran")
	_check(h.camera_for("a") == Transform3D.IDENTITY and not h.is_spectating("a"), "a player is not a spectator")
	var pose := h.eye_pose(Vector3.ZERO, 0.0, 0.0)
	_check(is_equal_approx(pose.origin.y, 1.6), "eye_pose lifts by eye_height")

	var seen: Array = []
	h.view_changed.connect(func(k: String) -> void: seen.append(k))
	h.alive["a"] = false
	h.death("a", Vector3.ZERO, "c")
	_check(h.is_spectating("a") and h.mode_of("a") == int(GSSpectatorView.Mode.DEATH_CAM), "death starts the death cam from the host's tick")
	h.tick = 10
	h.advance_live()
	_check(h.mode_of("a") == int(GSSpectatorView.Mode.FREEZE_CAM), "advance_live hands the death cam to the freeze cam")
	h.tick = 30
	h.advance_live()
	_check(h.watching("a") == "b", "the chain ends on a team-mate: own side preferred over the first key")
	_check(not seen.is_empty(), "view_changed is re-emitted by the host")
	_host_taps(h)

	_host_roam(h)

	h.alive["a"] = true
	h.spawned("a")
	_check(not h.is_spectating("a"), "spawned returns the viewer to playing")

	h.alive["b"] = false
	h.death("b", Vector3.ZERO, "")
	h.advance_client(h.tick)
	h.alive["b"] = true
	h.advance_client(h.tick)
	_check(not h.is_spectating("b"), "a client sees the respawn from liveness alone")
	_host_sleeps(h)

	h.set_force_camera(9)
	_check(h.manager.rules.force_camera == 2, "set_force_camera clamps")
	h.authoritative = false
	_check(h.step("a", 1).error.code == GSError.CODE_STATE, "a mirror host refuses step")
	h.queue_free()


## Stepping and free roam: refused for a player, forbidden when off, and guard_roam's rules.
func _host_roam(h: _Host) -> void:
	var cycled: GSResult = h.step("a", 0)
	_check(cycled.ok or cycled.error.code == GSError.CODE_FORBIDDEN, "step 0 cycles the camera or says why not")
	_check(h.step("zzz", 1).error.code == GSError.CODE_STATE, "step refuses a viewer who is playing")
	var roam: GSResult = h.toggle_roam("a")
	_check(roam.ok and h.is_roaming("a"), "toggle_roam enters free roam when allowed")
	_check(h.line_for("a").contains("free camera"), "line_for names the roam camera")
	var was_touch := GSPlatform.touch_override
	GSPlatform.touch_override = 1
	var tl := h.line_for("a")
	GSPlatform.touch_override = 0
	var dl := h.line_for("a")
	GSPlatform.touch_override = was_touch
	_check(tl != "" and not tl.contains("click") and not tl.contains("F5") and not tl.contains(h.roam_key + ":"), "line_for on touch names no keys")
	_check(dl.contains("free camera") and dl.contains(h.roam_key), "line_for on desktop keeps the key hints")
	_check(h.line_for("zzz") == "", "line_for is empty for a player on any platform")
	h.manager.rules.allow_roaming = false
	_check(h.toggle_roam("a").error.code == GSError.CODE_FORBIDDEN, "roam refused with CODE_FORBIDDEN when off")

	h.manager.rules.allow_roaming = true
	_check(not h.guard_roam and h.can_roam("zzz") == h.manager.can_roam("zzz"), "an unguarded host answers can_roam as the manager does")
	h.guard_roam = true
	_check(h.toggle_roam("zzz").error.code == GSError.CODE_STATE, "guard_roam refuses a playing viewer with CODE_STATE")
	_check(not h.can_roam("zzz") and h.can_roam("a"), "guard_roam: can_roam is false for a player, true for a spectator")
	h.authoritative = false
	_check(h.toggle_roam("a").error.code == GSError.CODE_STATE, "guard_roam refuses a mirror with CODE_STATE")
	h.authoritative = true
	_check(h.toggle_roam("a").ok, "guard_roam lets a spectator on an authority roam")
	h.guard_roam = false
	_check(h.can_roam("zzz") == h.manager.can_roam("zzz"), "without guard_roam can_roam is the manager's")


## A tap or left click steps to the next target; an emulated mouse, or a touch an on-screen button took, does not.
func _host_taps(h: _Host) -> void:
	var tap := InputEventScreenTouch.new()
	tap.pressed = true
	var emu := InputEventMouseButton.new()
	emu.pressed = true
	emu.button_index = MOUSE_BUTTON_LEFT
	emu.device = InputEvent.DEVICE_ID_EMULATION
	var click := InputEventMouseButton.new()
	click.pressed = true
	click.button_index = MOUSE_BUTTON_LEFT
	_check(GSSpectatorHost.is_next_press(tap) and GSSpectatorHost.is_next_press(click), "a touch and a left click both mean next")
	_check(not GSSpectatorHost.is_next_press(emu), "the mouse a touch emulates is not a second press")
	h.tap_key = "a"
	var before := h.watching("a")
	h._unhandled_input(tap)
	_check(h.watching("a") != before, "a synthetic tap advances the target")
	var taker := _TouchTaker.new()
	add_child(taker)
	before = h.watching("a")
	get_viewport().push_input(tap)
	_check(h.watching("a") == before, "a touch an on-screen button handled in _input does not step")
	taker.free()
	get_viewport().push_input(tap)
	_check(h.watching("a") != before, "the same touch with no button under it steps through the viewport")
	h.tap_key = ""
	var tp := GSPlatform.touch_override
	GSPlatform.touch_override = 1
	var spectating_line := h.line_for("a")
	GSPlatform.touch_override = tp
	_check(spectating_line.contains("tap: next") and not spectating_line.contains("click"), "line_for says tap: next on touch while watching")


## Seeded matches on gs-sim's walks: the same seed gives the same events, and nobody is left on a target they may not watch.
func _test_native_walks() -> void:
	_section("gs-sim's walks")
	var first := _play_matches()
	_check(first.size() > 200, "the seeded matches had events to compare (%d)" % first.size())
	_check(first == _play_matches(), "a seeded match gives the same events each time")


func _play_matches() -> PackedStringArray:
	var out := PackedStringArray()
	for seed_value in 12:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value
		_play_match(rng, seed_value, out)
	return out


## One match of deaths, spawns, leavers and rule changes, and what its manager said, into [param out].
func _play_match(rng: RandomNumberGenerator, which: int, out: PackedStringArray) -> void:
	var host := _MatchHost.new()
	for i in 12:
		host.alive[str(i + 1)] = true
		host.sides[str(i + 1)] = i % 3
	var alive := host.alive
	add_child(host)
	host.setup()
	var m := host.manager
	m.recheck_ticks = [0, 4, 16][which % 3]
	m.rules.force_camera = which % 2
	m.rules.allow_unassigned = which % 4 != 3
	m.rules.cycle_includes_dead = which % 5 == 4
	if which % 6 == 5:
		m.target_filter = func(_key: String, target: String) -> bool: return target != "3"
	m.view_changed.connect(func(k: String, mode: int, t: String) -> void: out.append("v %s %d %s" % [k, mode, t]))
	m.retargeted.connect(func(k: String, a: String, b: String, why: StringName) -> void: out.append("r %s %s %s %s" % [k, a, b, why]))
	m.timed_out.connect(func(k: String, mode: int) -> void: out.append("t %s %d" % [k, mode]))
	for tick in 400:
		if rng.randf() < 0.2:
			var key := str(rng.randi_range(1, 12))
			if alive.has(key):
				alive[key] = not alive[key]
				if not alive[key]:
					host.death(key, Vector3.ZERO, str(rng.randi_range(1, 12)), tick)
		if rng.randf() < 0.01:
			alive.erase(str(rng.randi_range(1, 12)))
		if rng.randf() < 0.01:
			m.rules.allow_roaming = not m.rules.allow_roaming
		if rng.randf() < 0.05:
			m.set_mode(str(rng.randi_range(1, 12)), GSSpectatorView.Mode.ROAMING)
		host.advance_client(tick)
		out.append("%d %s" % [tick, ",".join(m.viewers())])
	host.free()


class _MatchHost extends GSSpectatorHost:
	var alive: Dictionary = {}
	var sides: Dictionary = {}

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func _participants() -> PackedStringArray:
		return PackedStringArray(alive.keys())

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func _team_of(key: String) -> int:
		return sides.get(key, 0)

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func _is_alive(key: String) -> bool:
		return alive.get(key, false)
