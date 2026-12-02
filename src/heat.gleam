//// Heat gun mode: every line from the drawing is metal that heats up, glows,
//// sags, and melts quickly into glowing droplets under the user's cursor.

import gleam/dict.{type Dict}
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import render.{type TimedPath, TimedPath}
import shape.{type Path, type Point, Line, Path, Point}

const max_seg_len = 24.0

const soften_temp = 0.30

const melt_temp = 0.65

const break_temp = 0.72

const gravity = 560.0

const floor_y = 486.0

const wall_x = 492.0

pub type MetalNode {
  MetalNode(
    id: Int,
    x: Float,
    y: Float,
    vx: Float,
    vy: Float,
    temp: Float,
    melted: Bool,
  )
}

pub type MetalRod {
  MetalRod(a: Int, b: Int, len: Float, thickness: Float, broken: Bool)
}

pub type HeatState {
  HeatState(
    nodes: Dict(Int, MetalNode),
    rods: List(MetalRod),
    cursor: Option(#(Float, Float)),
    boost: Bool,
  )
}

pub fn empty() -> HeatState {
  HeatState(nodes: dict.new(), rods: [], cursor: None, boost: False)
}

/// Build a metal structure from a list of drawing paths, subdividing long lines
/// so the heat gun can heat and melt local sections of any bar.
pub fn from_paths(paths: List(Path)) -> HeatState {
  let #(nodes, rods, _) =
    list.fold(paths, #(dict.new(), [], 0), fn(acc, path) {
      case path.shape {
        Line(a, b) -> add_line(acc, a, b, path.thickness)
      }
    })
  HeatState(nodes: nodes, rods: list.reverse(rods), cursor: None, boost: False)
}

fn add_line(
  acc: #(Dict(Int, MetalNode), List(MetalRod), Int),
  a: Point,
  b: Point,
  thickness: Float,
) -> #(Dict(Int, MetalNode), List(MetalRod), Int) {
  let dx = b.x -. a.x
  let dy = b.y -. a.y
  let len = result.unwrap(float.square_root(dx *. dx +. dy *. dy), 0.0)
  case len <. 0.5 {
    True -> acc
    False -> {
      let steps = int.max(1, float.round(len /. max_seg_len))
      let seg_len = len /. int.to_float(steps)
      let #(nodes, rods, next_id) = acc
      let first_id = next_id
      let nodes =
        dict.insert(
          nodes,
          first_id,
          MetalNode(first_id, a.x, a.y, 0.0, 0.0, 0.0, False),
        )
      add_subdivisions(
        nodes,
        rods,
        first_id,
        first_id + 1,
        1,
        steps,
        a,
        dx,
        dy,
        seg_len,
        float.max(thickness, 2.0),
      )
    }
  }
}

fn add_subdivisions(
  nodes: Dict(Int, MetalNode),
  rods: List(MetalRod),
  prev_id: Int,
  next_id: Int,
  i: Int,
  steps: Int,
  a: Point,
  dx: Float,
  dy: Float,
  seg_len: Float,
  thickness: Float,
) -> #(Dict(Int, MetalNode), List(MetalRod), Int) {
  case i > steps {
    True -> #(nodes, rods, next_id)
    False -> {
      let t = int.to_float(i) /. int.to_float(steps)
      let x = a.x +. dx *. t
      let y = a.y +. dy *. t
      let node = MetalNode(next_id, x, y, 0.0, 0.0, 0.0, False)
      let rod = MetalRod(prev_id, next_id, seg_len, thickness, False)
      add_subdivisions(
        dict.insert(nodes, next_id, node),
        [rod, ..rods],
        next_id,
        next_id + 1,
        i + 1,
        steps,
        a,
        dx,
        dy,
        seg_len,
        thickness,
      )
    }
  }
}

pub fn set_cursor(state: HeatState, x: Float, y: Float) -> HeatState {
  HeatState(..state, cursor: Some(#(x, y)))
}

pub fn clear_cursor(state: HeatState) -> HeatState {
  HeatState(..state, cursor: None, boost: False)
}

pub fn set_boost(state: HeatState, boost: Bool) -> HeatState {
  HeatState(..state, boost: boost)
}

/// Advance the heat gun simulation by `dt` seconds.
pub fn step(state: HeatState, dt: Float) -> HeatState {
  let dt = float.min(dt, 0.05)

  // 1. Heat from cursor + passive cooling.
  let #(radius, power) = case state.boost {
    True -> #(145.0, 5.0)
    False -> #(95.0, 2.8)
  }
  let nodes =
    dict.map_values(state.nodes, fn(_id, n) {
      let #(add_t, push_x, push_y) = case state.cursor {
        None -> #(0.0, 0.0, 0.0)
        Some(#(cx, cy)) -> {
          let dx = n.x -. cx
          let dy = n.y -. cy
          let dist = result.unwrap(float.square_root(dx *. dx +. dy *. dy), 999.0)
          case dist <. radius {
            True -> {
              let falloff = 1.0 -. dist /. radius
              let heat_gain = power *. falloff *. dt
              // Gentle air blast when holding click.
              let #(px, py) = case state.boost && dist >. 1.0 {
                True -> #(
                  dx /. dist *. 180.0 *. falloff *. dt,
                  dy /. dist *. 180.0 *. falloff *. dt,
                )
                False -> #(0.0, 0.0)
              }
              #(heat_gain, px, py)
            }
            False -> #(0.0, 0.0, 0.0)
          }
        }
      }
      let temp = float.clamp(n.temp +. add_t -. 0.14 *. dt, min: 0.0, max: 1.35)
      let melted = n.melted || temp >=. melt_temp
      // Softened or melted metal moves under gravity; cold solid metal stays put.
      case melted {
        True -> {
          // Molten metal flows when hot, and slows/freezes as it cools on the floor.
          let fluidity = float.clamp(temp /. 0.55, min: 0.0, max: 1.0)
          let vx = { n.vx +. push_x } *. { 0.90 +. 0.07 *. fluidity }
          let vy = { n.vy +. push_y +. gravity *. dt } *. 0.98
          let nx = float.clamp(n.x +. vx *. dt, min: 0.0 -. wall_x, max: wall_x)
          let ny = n.y +. vy *. dt
          case ny >=. floor_y {
            True -> {
              // Spread slightly on impact while molten, freeze once cooled.
              let spread = case temp >. 0.45 && float.absolute_value(vy) >. 25.0 {
                True ->
                  case int.is_even(n.id) {
                    True -> 45.0 *. fluidity
                    False -> -45.0 *. fluidity
                  }
                False -> 0.0
              }
              MetalNode(
                ..n,
                x: nx,
                y: floor_y,
                vx: { vx +. spread } *. { 0.78 +. 0.14 *. fluidity },
                vy: 0.0,
                temp: temp,
                melted: True,
              )
            }
            False ->
              MetalNode(
                ..n,
                x: nx,
                y: ny,
                vx: vx,
                vy: vy,
                temp: temp,
                melted: True,
              )
          }
        }
        False ->
          case temp >=. soften_temp {
            True -> {
              let soft =
                float.clamp(
                  { temp -. soften_temp } /. { melt_temp -. soften_temp },
                  min: 0.0,
                  max: 1.0,
                )
              let vx = { n.vx +. push_x *. soft } *. 0.86
              let vy = { n.vy +. gravity *. soft *. 0.45 *. dt } *. 0.86
              let nx =
                float.clamp(n.x +. vx *. dt, min: 0.0 -. wall_x, max: wall_x)
              let ny = float.min(n.y +. vy *. dt, floor_y)
              MetalNode(..n, x: nx, y: ny, vx: vx, vy: vy, temp: temp)
            }
            False -> MetalNode(..n, vx: 0.0, vy: 0.0, temp: temp)
          }
      }
    })

  // 2. Heat conduction + breaking + length relaxation along unbroken rods.
  let #(nodes, rods) =
    list.fold(state.rods, #(nodes, []), fn(acc, r) {
      let #(ns, rs) = acc
      case r.broken {
        True -> #(ns, [r, ..rs])
        False ->
          case dict.get(ns, r.a), dict.get(ns, r.b) {
            Ok(a), Ok(b) -> {
              let avg_t = { a.temp +. b.temp } /. 2.0
              case avg_t >=. break_temp || { a.melted && b.melted } {
                True -> #(ns, [MetalRod(..r, broken: True), ..rs])
                False -> {
                  // Conduct heat between connected ends.
                  let flow = { b.temp -. a.temp } *. 1.2 *. dt
                  let a =
                    MetalNode(
                      ..a,
                      temp: float.clamp(a.temp +. flow, min: 0.0, max: 1.35),
                    )
                  let b =
                    MetalNode(
                      ..b,
                      temp: float.clamp(b.temp -. flow, min: 0.0, max: 1.35),
                    )
                  // Relax rod length slightly so softened sections droop realistically.
                  let dx = b.x -. a.x
                  let dy = b.y -. a.y
                  let dist =
                    result.unwrap(float.square_root(dx *. dx +. dy *. dy), 1.0)
                  let #(a, b) = case dist >. 0.001 && { a.temp >=. soften_temp || b.temp >=. soften_temp } {
                    True -> {
                      let diff = { dist -. r.len } /. dist *. 0.35
                      let cx = dx *. diff
                      let cy = dy *. diff
                      let wa = case a.temp >=. soften_temp {
                        True -> 1.0
                        False -> 0.0
                      }
                      let wb = case b.temp >=. soften_temp {
                        True -> 1.0
                        False -> 0.0
                      }
                      let wsum = wa +. wb
                      case wsum >. 0.0 {
                        True -> #(
                          MetalNode(
                            ..a,
                            x: a.x +. cx *. wa /. wsum,
                            y: a.y +. cy *. wa /. wsum,
                          ),
                          MetalNode(
                            ..b,
                            x: b.x -. cx *. wb /. wsum,
                            y: b.y -. cy *. wb /. wsum,
                          ),
                        )
                        False -> #(a, b)
                      }
                    }
                    False -> #(a, b)
                  }
                  let ns = ns |> dict.insert(r.a, a) |> dict.insert(r.b, b)
                  #(ns, [r, ..rs])
                }
              }
            }
            _, _ -> #(ns, [r, ..rs])
          }
      }
    })

  HeatState(..state, nodes: nodes, rods: list.reverse(rods))
}

/// Export the current metal (unbroken segments + solidified droplets) as Paths
/// so switching to Magnetic or Gravity mode preserves the melted shape.
pub fn to_paths(state: HeatState) -> List(Path) {
  let rod_paths =
    list.filter_map(state.rods, fn(r) {
      case r.broken {
        True -> Error(Nil)
        False ->
          case dict.get(state.nodes, r.a), dict.get(state.nodes, r.b) {
            Ok(a), Ok(b) ->
              Ok(Path(
                Line(Point(a.x, a.y), Point(b.x, b.y)),
                0.0,
                0.0,
                r.thickness,
              ))
            _, _ -> Error(Nil)
          }
      }
    })
  let drop_paths =
    dict.values(state.nodes)
    |> list.filter_map(fn(n) {
      case n.melted {
        False -> Error(Nil)
        True ->
          Ok(Path(
            Line(Point(n.x -. 2.5, n.y), Point(n.x +. 2.5, n.y)),
            0.0,
            0.0,
            4.0,
          ))
      }
    })
  list.append(rod_paths, drop_paths)
}

/// Render all metal rods, molten droplets, and the heat gun cursor reticle.
pub fn to_render_paths(state: HeatState) -> List(TimedPath) {
  let rod_paths =
    list.filter_map(state.rods, fn(r) {
      case r.broken {
        True -> Error(Nil)
        False ->
          case dict.get(state.nodes, r.a), dict.get(state.nodes, r.b) {
            Ok(a), Ok(b) -> {
              let t = { a.temp +. b.temp } /. 2.0
              Ok(TimedPath(
                points: [Point(a.x, a.y), Point(b.x, b.y)],
                thickness: r.thickness,
                color: metal_color(t),
                start: 0.0,
                end: 0.0,
                until: -1.0,
                fill: False,
              ))
            }
            _, _ -> Error(Nil)
          }
      }
    })

  let drop_paths =
    dict.values(state.nodes)
    |> list.filter_map(fn(n) {
      case n.melted {
        False -> Error(Nil)
        True ->
          Ok(TimedPath(
            points: [Point(n.x -. 0.5, n.y), Point(n.x +. 0.5, n.y)],
            thickness: 6.0,
            color: metal_color(n.temp),
            start: 0.0,
            end: 0.0,
            until: -1.0,
            fill: False,
          ))
      }
    })

  let reticle = case state.cursor {
    None -> []
    Some(#(cx, cy)) -> {
      let #(r, col) = case state.boost {
        True -> #(145.0, "rgba(255, 160, 60, 0.55)")
        False -> #(95.0, "rgba(255, 110, 40, 0.35)")
      }
      [
        TimedPath(
          points: ring(cx, cy, r, 24),
          thickness: 2.0,
          color: col,
          start: 0.0,
          end: 0.0,
          until: -1.0,
          fill: False,
        ),
        TimedPath(
          points: ring(cx, cy, r *. 0.35, 16),
          thickness: 1.5,
          color: "rgba(255, 220, 120, 0.45)",
          start: 0.0,
          end: 0.0,
          until: -1.0,
          fill: False,
        ),
      ]
    }
  }

  list.flatten([rod_paths, drop_paths, reticle])
}

fn metal_color(t: Float) -> String {
  case t {
    _ if t <. 0.12 -> "#b8c4d0"
    _ if t <. 0.28 -> "#c9967a"
    _ if t <. 0.45 -> "#e65c2e"
    _ if t <. 0.65 -> "#ff7b1a"
    _ if t <. 0.85 -> "#ffc033"
    _ -> "#fff4bf"
  }
}

fn ring(cx: Float, cy: Float, r: Float, n: Int) -> List(Point) {
  ring_loop(cx, cy, r, 0, n, [])
}

fn ring_loop(
  cx: Float,
  cy: Float,
  r: Float,
  i: Int,
  n: Int,
  acc: List(Point),
) -> List(Point) {
  case i > n {
    True -> list.reverse(acc)
    False -> {
      let angle = 6.283185307 *. int.to_float(i) /. int.to_float(n)
      let x = cx +. r *. cos_approx(angle)
      let y = cy +. r *. sin_approx(angle)
      ring_loop(cx, cy, r, i + 1, n, [Point(x, y), ..acc])
    }
  }
}

fn sin_approx(a: Float) -> Float {
  let pi = 3.141592653589793
  let a = case a >. pi {
    True -> a -. 2.0 *. pi
    False -> a
  }
  let a2 = a *. a
  a *. { 1.0 -. a2 /. 6.0 +. a2 *. a2 /. 120.0 -. a2 *. a2 *. a2 /. 5040.0 }
}

fn cos_approx(a: Float) -> Float {
  let pi = 3.141592653589793
  let half = pi /. 2.0
  let shifted = a +. half
  let shifted = case shifted >. 2.0 *. pi {
    True -> shifted -. 2.0 *. pi
    False -> shifted
  }
  sin_approx(shifted)
}
