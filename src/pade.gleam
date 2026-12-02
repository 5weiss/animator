//// Rational (Padé-style) fit: y ≈ P(x) / Q(x) with Q(0) = 1. Unlike a
//// polynomial, its continuation can have poles, where Q(z) = 0 and the
//// continuation blows up. Those poles are drawn as red crosses.

import gleam/list
import poly.{type Complex, type PolyState}
import render.{type TimedPath}
import shape.{type Point}

/// Numerator and denominator degree from the shape slider's polynomial degree.
fn pade_degree(degree: Int) -> Int {
  case { degree + 1 } / 2 {
    d if d > 3 -> 3
    d -> d
  }
}

/// Fit y = P(x) / Q(x) with numerator degree m and denominator degree n.
/// Rewritten as P(x) - y·(Q(x) - 1) = y, which is linear in the unknowns.
pub fn fit_rational(
  points: List(Point),
  m: Int,
  n: Int,
) -> #(List(Float), List(Float)) {
  case list.length(points) < 3 {
    True -> #([0.0, 1.0], [1.0])
    False -> {
      let rows =
        list.map(list.map(points, poly.to_math), fn(pt) {
          let #(x, y) = pt
          let num = poly.powers(x, m)
          let den = list.map(list.drop(poly.powers(x, n), 1), fn(c) { 0.0 -. y *. c })
          #(list.append(num, den), y)
        })
      let coeffs = poly.least_squares(rows, m + 1 + n)
      let #(num, den) = list.split(coeffs, m + 1)
      #(num, [1.0, ..den])
    }
  }
}

pub fn to_render_paths(state: PolyState) -> List(TimedPath) {
  let deg = pade_degree(state.degree)
  let #(p, q) = fit_rational(state.stroke, deg, deg)
  let f = fn(z: Complex) -> Complex {
    poly.cdiv(poly.eval_complex(p, z), poly.eval_complex(q, z))
  }
  poly.warp_paths(f, state, poly.roots(q))
}
