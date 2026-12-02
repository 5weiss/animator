//// Polynomial fitting and analytic continuation.
////
//// Free-draw a curve, fit y = P(x) by least squares, and show it three ways:
////   - poly:   a conformal grid z = x + iy warping into w = P(z)
////   - slices: the curves P(x + iy) for a range of y, swept out over time
////   - pade:   a rational fit P/Q (see pade.gleam) with poles
//// Points that leave the view are cut off rather than clamped, so lines run
//// off the canvas instead of bunching at its edge.

import gleam/float
import gleam/int
import gleam/list
import render.{type TimedPath, TimedPath}
import shape.{type Point, Point}

/// World units per 1.0 in math coordinates (so the canvas is [-2, 2] × [-2, 2]).
const scale = 250.0

/// Math units beyond which a point counts as out of view and is cut off.
const view = 3.0

const frame_count = 60

const frame_tenths = 0.5

const slice_tenths = 2.0

pub type Complex =
  #(Float, Float)

pub type PolyState {
  PolyState(stroke: List(Point), degree: Int)
}

/// Degree 1..7 chosen from the shape slider (0..100).
pub fn degree_from_slider(shape_slider: Int) -> Int {
  int.clamp(1 + shape_slider * 6 / 100, min: 1, max: 7)
}

/// A default S-curve so the modes are interesting as soon as they open.
pub fn default_state(shape_slider: Int) -> PolyState {
  let pts =
    list.map([-1.4, -1.1, -0.8, -0.5, -0.2, 0.1, 0.4, 0.7, 1.0, 1.3], fn(x) {
      let y = 0.55 *. x *. x *. x -. 0.75 *. x
      from_math(x, y)
    })
  PolyState(stroke: pts, degree: degree_from_slider(shape_slider))
}

pub fn to_math(p: Point) -> #(Float, Float) {
  #(p.x /. scale, 0.0 -. p.y /. scale)
}

pub fn from_math(x: Float, y: Float) -> Point {
  Point(x *. scale, 0.0 -. y *. scale)
}

// ── Least squares ─────────────────────────────────────────────────────────────

/// Fit a polynomial of degree `degree` to the stroke. Returns the coefficients
/// c0, c1, ..., cd in increasing power order.
pub fn fit(points: List(Point), degree: Int) -> List(Float) {
  case list.length(points) < 2 {
    True -> [0.0, 1.0]
    False -> {
      let rows =
        list.map(list.map(points, to_math), fn(pt) {
          #(powers(pt.0, degree), pt.1)
        })
      least_squares(rows, degree + 1)
    }
  }
}

/// [1, x, x^2, ..., x^degree]
pub fn powers(x: Float, degree: Int) -> List(Float) {
  list.map(range(degree + 1), fn(k) { pow_int(x, k) })
}

/// Solve the least-squares problem where each row is #(features, target) and
/// there are `size` unknowns. A tiny ridge term keeps it stable.
pub fn least_squares(rows: List(#(List(Float), Float)), size: Int) -> List(Float) {
  let matrix =
    list.map(range(size), fn(r) {
      let lhs =
        list.map(range(size), fn(c) {
          let s =
            list.fold(rows, 0.0, fn(acc, row) {
              acc +. nth(row.0, r) *. nth(row.0, c)
            })
          case r == c {
            True -> s +. 0.0001
            False -> s
          }
        })
      let rhs =
        list.fold(rows, 0.0, fn(acc, row) { acc +. nth(row.0, r) *. row.1 })
      list.append(lhs, [rhs])
    })
  gauss_solve(matrix)
}

fn pow_int(x: Float, n: Int) -> Float {
  case n <= 0 {
    True -> 1.0
    False -> x *. pow_int(x, n - 1)
  }
}

fn range(n: Int) -> List(Int) {
  range_acc(n - 1, [])
}

fn range_acc(i: Int, acc: List(Int)) -> List(Int) {
  case i < 0 {
    True -> acc
    False -> range_acc(i - 1, [i, ..acc])
  }
}

// Gaussian elimination with partial pivoting on an m × (m+1) augmented matrix.
fn gauss_solve(matrix: List(List(Float))) -> List(Float) {
  let upper = eliminate(matrix, 0, [])
  back_substitute(upper, [])
}

fn eliminate(
  rows: List(List(Float)),
  col: Int,
  done: List(List(Float)),
) -> List(List(Float)) {
  case rows {
    [] -> done
    _ -> {
      let #(pivot, rest) = pick_pivot(rows, col)
      let pval = nth(pivot, col)
      let reduced =
        list.map(rest, fn(row) {
          let factor = case float.absolute_value(pval) <. 0.000000001 {
            True -> 0.0
            False -> nth(row, col) /. pval
          }
          list.map2(row, pivot, fn(a, b) { a -. factor *. b })
        })
      eliminate(reduced, col + 1, [pivot, ..done])
    }
  }
}

fn pick_pivot(
  rows: List(List(Float)),
  col: Int,
) -> #(List(Float), List(List(Float))) {
  let best =
    list.fold(rows, #([], -1.0), fn(acc, row) {
      let v = float.absolute_value(nth(row, col))
      case v >. acc.1 {
        True -> #(row, v)
        False -> acc
      }
    }).0
  #(best, remove_first(rows, best))
}

fn remove_first(
  rows: List(List(Float)),
  target: List(Float),
) -> List(List(Float)) {
  case rows {
    [] -> []
    [h, ..t] ->
      case h == target {
        True -> t
        False -> [h, ..remove_first(t, target)]
      }
  }
}

// `upper_rev` has the last row first.
fn back_substitute(
  upper_rev: List(List(Float)),
  solved: List(Float),
) -> List(Float) {
  case upper_rev {
    [] -> solved
    [row, ..rest] -> {
      let m = list.length(row) - 1
      let col = m - 1 - list.length(solved)
      let diag = nth(row, col)
      let rhs = nth(row, m)
      let tail_coeffs =
        list.drop(row, col + 1) |> list.take(list.length(solved))
      let sum =
        list.fold(list.zip(tail_coeffs, solved), 0.0, fn(acc, pair) {
          acc +. pair.0 *. pair.1
        })
      let x = case float.absolute_value(diag) <. 0.000000001 {
        True -> 0.0
        False -> { rhs -. sum } /. diag
      }
      back_substitute(rest, [x, ..solved])
    }
  }
}

pub fn nth(xs: List(Float), i: Int) -> Float {
  case xs, i {
    [h, ..], 0 -> h
    [_, ..t], n if n > 0 -> nth(t, n - 1)
    _, _ -> 0.0
  }
}

// ── Complex arithmetic ────────────────────────────────────────────────────────

pub fn cadd(a: Complex, b: Complex) -> Complex {
  #(a.0 +. b.0, a.1 +. b.1)
}

pub fn csub(a: Complex, b: Complex) -> Complex {
  #(a.0 -. b.0, a.1 -. b.1)
}

pub fn cmul(a: Complex, b: Complex) -> Complex {
  #(a.0 *. b.0 -. a.1 *. b.1, a.0 *. b.1 +. a.1 *. b.0)
}

/// Division. Dividing by (almost) zero gives a huge value, which is cut off
/// from the view like any other far-away point.
pub fn cdiv(a: Complex, b: Complex) -> Complex {
  let d = b.0 *. b.0 +. b.1 *. b.1
  case d <. 0.000000000000000001 {
    True -> #(1000000.0, 0.0)
    False -> {
      let num = cmul(a, #(b.0, 0.0 -. b.1))
      #(num.0 /. d, num.1 /. d)
    }
  }
}

/// Evaluate c0 + c1 z + ... + cn z^n at a complex z (Horner's method).
pub fn eval_complex(coeffs: List(Float), z: Complex) -> Complex {
  list.fold_right(coeffs, #(0.0, 0.0), fn(acc, c) {
    cadd(cmul(acc, z), #(c, 0.0))
  })
}

/// Every complex root of c0 + c1 z + ... + cn z^n, by Durand–Kerner iteration.
pub fn roots(coeffs: List(Float)) -> List(Complex) {
  let n = list.length(coeffs) - 1
  case list.last(coeffs) {
    Error(Nil) -> []
    Ok(lead) ->
      case n < 1 || float.absolute_value(lead) <. 0.000000001 {
        True -> []
        False -> {
          let monic = list.map(coeffs, fn(c) { c /. lead })
          let start = guesses(n, #(1.0, 0.0), [])
          list.fold(list.repeat(Nil, 200), start, fn(rs, _) {
            dk_step(rs, monic)
          })
        }
      }
  }
}

fn guesses(k: Int, z: Complex, acc: List(Complex)) -> List(Complex) {
  case k == 0 {
    True -> list.reverse(acc)
    False -> guesses(k - 1, cmul(z, #(0.4, 0.9)), [z, ..acc])
  }
}

fn dk_step(roots: List(Complex), monic: List(Float)) -> List(Complex) {
  let indexed = list.index_map(roots, fn(z, i) { #(z, i) })
  list.map(indexed, fn(pair) {
    let #(z, i) = pair
    let p = eval_complex(monic, z)
    let denom =
      list.fold(indexed, #(1.0, 0.0), fn(acc, other) {
        let #(w, j) = other
        case i == j {
          True -> acc
          False -> cmul(acc, csub(z, w))
        }
      })
    csub(z, cdiv(p, denom))
  })
}

// ── Drawing helpers ───────────────────────────────────────────────────────────

fn in_view(p: #(Float, Float)) -> Bool {
  float.absolute_value(p.0) <=. view && float.absolute_value(p.1) <=. view
}

/// Split a polyline (in math coordinates) into the runs that stay in view.
fn runs(points: List(#(Float, Float))) -> List(List(#(Float, Float))) {
  let #(done, current) =
    list.fold(points, #([], []), fn(acc, p) {
      let #(done, current) = acc
      case in_view(p) {
        True -> #(done, [p, ..current])
        False -> #(close_run(done, current), [])
      }
    })
  list.reverse(close_run(done, current))
}

fn close_run(
  done: List(List(#(Float, Float))),
  current: List(#(Float, Float)),
) -> List(List(#(Float, Float))) {
  case current {
    [] -> done
    _ -> [list.reverse(current), ..done]
  }
}

/// Stroke a math-coordinate polyline as one or more TimedPaths.
pub fn line_runs(
  points: List(#(Float, Float)),
  thickness: Float,
  color: String,
  start: Float,
  until: Float,
) -> List(TimedPath) {
  list.map(runs(points), fn(run) {
    TimedPath(
      points: list.map(run, fn(p) { from_math(p.0, p.1) }),
      thickness: thickness,
      color: color,
      start: start,
      end: start,
      until: until,
      fill: False,
    )
  })
}

/// Sample x across the view, [-2, 2].
fn sample_xs() -> List(Float) {
  list.map(range(81), fn(i) { int.to_float(i) *. 0.05 -. 2.0 })
}

fn stroke_path(state: PolyState) -> List(TimedPath) {
  case list.length(state.stroke) >= 2 {
    True -> [
      TimedPath(
        points: state.stroke,
        thickness: 4.0,
        color: "rgba(255, 255, 255, 0.35)",
        start: 0.0,
        end: 0.0,
        until: -1.0,
        fill: False,
      ),
    ]
    False -> []
  }
}

// ── poly mode: conformal grid warp w = f(z) ───────────────────────────────────

/// The grid warp for any analytic map f, with `poles` marked in red.
pub fn warp_paths(
  f: fn(Complex) -> Complex,
  state: PolyState,
  poles: List(Complex),
) -> List(TimedPath) {
  let real_curve =
    line_runs(
      list.map(sample_xs(), fn(x) { #(x, f(#(x, 0.0)).0) }),
      3.0,
      "#ffffff",
      0.0,
      -1.0,
    )
  let pole_marks =
    list.flat_map(poles, fn(p) {
      let #(re, im) = p
      let arm = 0.06
      list.append(
        line_runs(
          [#(re -. arm, im -. arm), #(re +. arm, im +. arm)],
          4.0,
          "rgba(255, 90, 90, 0.95)",
          0.0,
          -1.0,
        ),
        line_runs(
          [#(re -. arm, im +. arm), #(re +. arm, im -. arm)],
          4.0,
          "rgba(255, 90, 90, 0.95)",
          0.0,
          -1.0,
        ),
      )
    })
  list.flatten([warp_frames(f, 0), stroke_path(state), real_curve, pole_marks])
}

pub fn to_render_paths(state: PolyState) -> List(TimedPath) {
  let coeffs = fit(state.stroke, state.degree)
  warp_paths(fn(z) { eval_complex(coeffs, z) }, state, [])
}

fn warp_frames(f: fn(Complex) -> Complex, frame: Int) -> List(TimedPath) {
  case frame == frame_count {
    True -> []
    False -> {
      let t = int.to_float(frame) *. frame_tenths
      let until = case frame == frame_count - 1 {
        True -> -1.0
        False -> t +. frame_tenths
      }
      let u = int.to_float(frame) /. int.to_float(frame_count - 1)
      // Smoothstep easing for a clean warp.
      let s = u *. u *. { 3.0 -. 2.0 *. u }
      list.append(grid_lines(f, s, t, until), warp_frames(f, frame + 1))
    }
  }
}

fn grid_lines(
  f: fn(Complex) -> Complex,
  s: Float,
  t: Float,
  until: Float,
) -> List(TimedPath) {
  let lines = [-1.2, -0.9, -0.6, -0.3, 0.0, 0.3, 0.6, 0.9, 1.2]
  let samples = list.map(range(25), fn(i) { int.to_float(i) *. 0.1 -. 1.2 })
  // Blend from z (s = 0) to f(z) (s = 1).
  let map_pt = fn(z: Complex) -> #(Float, Float) {
    let #(wr, wi) = f(z)
    #(
      { 1.0 -. s } *. z.0 +. s *. wr,
      { 1.0 -. s } *. z.1 +. s *. wi,
    )
  }
  let horiz =
    list.flat_map(lines, fn(gy) {
      line_runs(
        list.map(samples, fn(gx) { map_pt(#(gx, gy)) }),
        1.5,
        "rgba(110, 210, 255, 0.45)",
        t,
        until,
      )
    })
  let vert =
    list.flat_map(lines, fn(gx) {
      line_runs(
        list.map(samples, fn(gy) { map_pt(#(gx, gy)) }),
        1.5,
        "rgba(255, 140, 200, 0.45)",
        t,
        until,
      )
    })
  list.append(horiz, vert)
}

// ── slices mode: the true continuation, one horizontal line at a time ─────────

/// For each height y in [-1.2, 1.2], the curve t ↦ P(t + iy) for t in [-2, 2].
/// The y = 0 curve is the real graph; the others are its continuation off the
/// real axis. Slices are swept in order of y, so the surface builds up.
pub fn slice_paths(state: PolyState) -> List(TimedPath) {
  let coeffs = fit(state.stroke, state.degree)
  let slices =
    list.flat_map(range(25), fn(k) {
      let y = int.to_float(k) *. 0.1 -. 1.2
      let t = int.to_float(k) *. slice_tenths
      let pts = list.map(sample_xs(), fn(x) { eval_complex(coeffs, #(x, y)) })
      line_runs(pts, 1.5, slice_color(y), t, -1.0)
    })
  list.flatten([stroke_path(state), slices])
}

fn slice_color(y: Float) -> String {
  case y <. -0.001, y >. 0.001 {
    True, _ -> "rgba(140, 190, 255, 0.6)"
    _, True -> "rgba(255, 150, 150, 0.6)"
    _, _ -> "#ffffff"
  }
}
