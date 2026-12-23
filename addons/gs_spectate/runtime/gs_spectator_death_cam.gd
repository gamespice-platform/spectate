extends RefCounted
## The parts of [GSSpectatorManager]'s death camera kept out of its file.

## The death camera under [member GSSpectatorRules.death_cam_on_body].
static func body_view(m: GSSpectatorManager, key: String, v: GSSpectatorView) -> Transform3D:
	var body := Vector3.INF
	if m.body_fn.is_valid():
		body = m.body_fn.call(key) as Vector3  # perf-lint: allow dynamic_call the game's body hook
	if not body.is_finite():
		body = v.death_position + Vector3.UP * 0.5
	# Away from the killer; with none (a fall, a suicide), behind where the body faced.
	var away := Vector3.ZERO
	if v.killer != "" and v.killer != key:
		var killer_pose := m._pose_of(v.killer)
		if m._pose_found:
			away = v.death_position - killer_pose.origin
	away.y = 0.0
	if away.length_squared() <= 0.0001:
		away = m._pose_of(key).basis.z
		away.y = 0.0
	away = away.normalized() if away.length_squared() > 0.0001 else Vector3.BACK
	var pivot := body + Vector3.UP * GSSpectatorManager.DEATH_PIVOT_HEIGHT
	away = m._back.choose(m.camera_world, m.camera_mask, key, v.death_position, v.death_position + Vector3.UP * GSSpectatorManager.DEATH_PIVOT_HEIGHT,
			away, GSSpectatorManager.DEATH_BACK_DISTANCE, GSSpectatorManager.DEATH_BACK_HEIGHT)
	var back := m._clear_of_level(key, pivot, body + away * GSSpectatorManager.DEATH_BACK_DISTANCE + Vector3.UP * GSSpectatorManager.DEATH_BACK_HEIGHT)
	return GSSpectatorBackDirection.looking_from(back, body)


## Whether the death camera stands back from the body: when the killer is [param near] it
## (the eye over the body would be over their head), or when the level stands between the
## camera and the killer at [param killer] (only with a [member GSSpectatorManager.camera_world]); the camera is
## [param look] pulled toward [param pivot] until clear, by a sweep that leaves the probe alone.
## Decided on the first frame of a death and kept for it ([member GSSpectatorManager._death_framing]), so a killer
## stepping in and out of reach does not cut the camera between two places.
static func stands_back(m: GSSpectatorManager, key: String, death: Vector3, pivot: Vector3, look: Vector3, killer: Vector3, near: bool) -> bool:
	if m._death_framing.has(key):
		var framed: Array = m._death_framing[key]  # perf-lint: allow untyped_array a [Vector3, bool] pair, read once per frame of a death cam
		if (framed[0] as Vector3).is_equal_approx(death):
			return bool(framed[1])
	if m.camera_world == null:
		return near  # Nothing to cast against, and nothing kept: a level set later is asked.
	var hidden := near
	if not hidden:
		var space := m.camera_world.direct_space_state  # perf-lint: allow singleton_lookup once per death, cached in _death_framing
		var from := pivot + (look - pivot).normalized() * GSCameraProbe.clear_length(space, pivot, look, 0.23, m.camera_mask)  # 0.23: the probe's radius and skin
		if space != null and from.distance_squared_to(killer) > 0.01:
			var ray := PhysicsRayQueryParameters3D.create(from, killer, m.camera_mask)  # perf-lint: allow alloc once per death, cached in _death_framing
			hidden = not space.intersect_ray(ray).is_empty()
	m._death_framing[key] = [death, hidden]  # perf-lint: allow alloc once per death, then the cached answer above
	return hidden
