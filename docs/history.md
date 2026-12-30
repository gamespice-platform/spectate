<p align="right"><a href="../README.md">← Back to README</a></p>

# GameSpice Spectate history

Kept because each could come back. The live rules are in [design.md](design.md).

## Nobody saw who shot them

Auto-retargeting moved every player off their own killer on the tick after they died. The freeze camera shows your killer, and your killer is on the other side, which is exactly the target `force_camera 1` forbids. So the per-tick "is this target still allowed" sweep fired on the freeze camera immediately, moved the view to a team-mate, and wiped the timer while it was at it. On any server with the default policy, nobody ever saw who shot them.

A rule that is right in general and wrong in the one case that matters, and invisible to every assertion about the camera's mode, because the mode was right the whole time and only the target had moved. Assert the target too.

## A bound nothing read

The history ring is validated against the delay because gs-timer once shipped `max_replay_seconds` as a documented setting nothing read, which on a server is a player idling in a run for hours. See [bugs-found](../../../docs/bugs-found.md).

## Mirrors drew from the origin

Before the wire carried `"d"`, every client drew every death camera from the world origin; before a mirror recorded history, turning on a delay put every followed camera at identity. Both are now rules in [design.md](design.md#a-mirror-is-told-records-its-own-history-and-refuses-to-start-the-chain).

## The death camera over the killer's head, and one probe eased toward two places

Fatal Contact's footage (2026-12-05, frame f29) had death cameras hovering just over the killer looking down at their feet: killed point-blank, the eye 2 m above the body was above the killer's head. The stand-back that already existed for a hidden killer now covers a killer within `DEATH_NEAR_DISTANCE` too. Making it fire found the second bug: the camera clipped both the over-the-body point and the stand-back point through the one probe each frame, and an eased probe asked for two places a frame stays near the first, so the stand-back stood about 1 m from the pivot instead of 2.5 m. Only the point used goes through the probe now, the hidden-killer ray is cast from an unprobed sweep, and `on_death` resets the probe because a death is a cut.

## The death camera stood back into a wall

Fatal Contact's footage (2026-12-05): killed point-blank with a wall behind the body, the stand-back went straight away from the killer, so the pulled-in eye sat at the wall and faced it. `GSSpectatorBackDirection` now tries the away direction, then eight turns of it (`TURNS`), and takes the first with full clearance, else the one with most room, decided once per death and cached with the death position. The selftest has a wall behind the body (fails without the change).
