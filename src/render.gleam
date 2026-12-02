//// Convert each shape into a list of points called a RenderPath.

import shape.{type Path, type Point, Line}

/// One path as canvas.mjs setDrawing consumes it (field by field): the
/// polyline, stroke colour/width, and the start and end times (in tenths of a second)
/// between which the reveal runs — so the renderer's clock needs no shape
/// knowledge.
pub type RenderPath {
  RenderPath(
    points: List(Point),
    thickness: Float,
    color: String,
    start: Float,
    end: Float,
  )
}

/// Like RenderPath, but disappears at `until` (in tenths of a second). A
/// negative `until` keeps the path visible forever. When `fill` is True, the
/// polygon is filled solid instead of stroked.
pub type TimedPath {
  TimedPath(
    points: List(Point),
    thickness: Float,
    color: String,
    start: Float,
    end: Float,
    until: Float,
    fill: Bool,
  )
}

// ── The canvas (canvas.mjs) ───────────────────────────────────────────────────

/// Replace the drawing being animated in the page's
/// `<canvas id="animation-canvas">` element. If that element doesn't appear within
/// about 10 seconds, this logs an error to the browser console. This keeps the
/// current time, so a drawing that replaces a finished one appears complete. To
/// animate it from the start, also call reset_clock.
@external(javascript, "./canvas.mjs", "setDrawing")
pub fn set_drawing(paths: List(RenderPath)) -> Nil

@external(javascript, "./canvas.mjs", "setTimedDrawing")
pub fn set_timed_drawing(paths: List(TimedPath)) -> Nil

/// Set the animation's speed, as a multiple of its normal speed: 1.0 is normal and
/// is where it starts, 0.0 pauses, and a negative rate plays it backward.
/// Time stops at the start of the drawing and when its last path finishes, so
/// playing a finished drawing again takes a call to reset_clock.
@external(javascript, "./canvas.mjs", "setSpeed")
pub fn set_speed(rate: Float) -> Nil

/// Jump the animation back to its start, where the canvas is empty.
@external(javascript, "./canvas.mjs", "resetClock")
pub fn reset_clock() -> Nil

/// Current animation clock, in tenths of a second.
@external(javascript, "./canvas.mjs", "getClock")
pub fn get_clock() -> Float

/// Draw a faint live stroke preview on top of the canvas while dragging.
@external(javascript, "./canvas.mjs", "setPreview")
pub fn set_preview(points: List(Point), color: String) -> Nil

/// Clear the live stroke preview.
@external(javascript, "./canvas.mjs", "clearPreview")
pub fn clear_preview() -> Nil

/// Register a one-shot callback for when the canvas clock reaches the end.
@external(javascript, "./canvas.mjs", "setOnEnd")
pub fn set_on_end(cb: fn() -> Nil) -> Nil

/// Clear any pending end-of-animation callback.
@external(javascript, "./canvas.mjs", "clearOnEnd")
pub fn clear_on_end() -> Nil

/// Register a per-frame callback (dt in seconds) for live interactive modes.
@external(javascript, "./canvas.mjs", "setOnFrame")
pub fn set_on_frame(cb: fn(Float) -> Nil) -> Nil

/// Clear any active per-frame callback.
@external(javascript, "./canvas.mjs", "clearOnFrame")
pub fn clear_on_frame() -> Nil

/// Bake persistent trail paths from the current batch onto the offscreen buffer.
@external(javascript, "./canvas.mjs", "bakeTrails")
pub fn bake_trails() -> Nil

/// Clear the offscreen trail buffer.
@external(javascript, "./canvas.mjs", "clearTrails")
pub fn clear_trails() -> Nil

pub fn render_path(path: Path, color: String) -> RenderPath {
  case path.shape {
    Line(a, b) ->
      RenderPath([a, b], path.thickness, color, path.start, path.end)
  }
}

pub fn render_timed_path(
  path: Path,
  color: String,
  until: Float,
) -> TimedPath {
  case path.shape {
    Line(a, b) ->
      TimedPath([a, b], path.thickness, color, path.start, path.end, until, False)
  }
}
