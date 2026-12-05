"""Estimate optical depth through a static groom for the three HDR studio lobes."""

import numpy as np


# Directions toward the lights in the comparison's Scene axes.
STUDIO_DIRECTIONS = ((-.67, .78, 1.03), (.40, .52, -1.0), (.94, .08, .53))
CELL = .024
DEPTH_SCALE = 8192
CORNERS = tuple((x, y, z) for x in (0, 1) for y in (0, 1) for z in (0, 1))


def _weights(grid_points):
    base = np.floor(grid_points).astype(np.int32)
    fractions = grid_points - base
    for corner in CORNERS:
        weight = np.prod(np.where(corner, fractions, 1 - fractions), axis=1)
        yield tuple((base + corner).T), weight


def _light_depth(points, starts, ends, segment_area, direction):
    toward = np.asarray(direction, dtype=np.float32)
    toward /= np.linalg.norm(toward)
    right = np.cross((0, 1, 0), toward)
    right /= np.linalg.norm(right)
    up = np.cross(toward, right)
    projected = points @ np.stack((right, up, toward), axis=1)
    origin = projected.min(axis=0) - 2 * CELL
    projected = (projected - origin) / CELL
    shape = np.ceil(projected.max(axis=0)).astype(np.int32) + 3
    extinction = np.zeros(shape, dtype=np.float32)

    # Distribute the projected fiber area across two samples per segment.
    # This estimates unoriented fiber extinction with a coarse density grid.
    delta = projected[ends] - projected[starts]
    mass = segment_area * (.42 / (CELL * CELL))
    for sample in (.25, .75):
        centers = projected[starts] + sample * delta
        for indices, weight in _weights(centers):
            np.add.at(extinction, indices, mass * weight)

    # Incoming light travels from high to low Z in this light's basis.
    # Count half the current cell when sampling a point inside it.
    integrated = np.cumsum(extinction[:, :, ::-1], axis=2)[:, :, ::-1]
    integrated -= extinction * .5
    depth = np.zeros(len(projected), dtype=np.float32)
    for indices, weight in _weights(projected):
        depth += integrated[indices] * weight
    return depth


def packed_depths(points, radius, offsets):
    """Return one unsigned 13-fractional-bit optical depth per lobe and point."""
    is_segment = np.ones(len(points) - 1, dtype=np.bool_)
    is_segment[offsets[1:-1] - 1] = False
    starts = np.flatnonzero(is_segment)
    ends = starts + 1
    lengths = np.linalg.norm(points[ends] - points[starts], axis=1)
    segment_area = lengths * (radius[starts] + radius[ends])
    depth = np.column_stack([
        _light_depth(points, starts, ends, segment_area, direction)
        for direction in STUDIO_DIRECTIONS
    ])
    return np.clip(np.rint(depth * DEPTH_SCALE), 0, 65535).astype('<u2')
