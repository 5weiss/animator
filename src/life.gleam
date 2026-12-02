//// Interactive Conway's Game of Life: small, solid white adjacent squares on a
//// 25×25 wrapping grid, with preset starting configs via the shape slider and
//// click/drag painting on the canvas.

import gleam/dict
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/set.{type Set}
import render.{type TimedPath, TimedPath}
import shape.{type Point, Point}

pub type Cell =
  #(Int, Int)

pub type Board {
  Board(alive: Set(Cell))
}

/// Grid size (n × n cells across the -500..500 canvas).
const grid_n = 25

/// World size of one cell (1000 / 25 = 40), directly touching neighbors.
const cell_size = 40.0

/// Number of generations to precompute and animate.
const frame_count = 120

/// Tenths of a second per generation (5 generations/sec).
const frame_tenths = 2.0

// ── Presets (selected by shape_slider 0..100) ────────────────────────────────

/// Starting configuration chosen from the shape slider value (0..100).
pub fn preset(shape_slider: Int) -> Board {
  let cells = case shape_slider {
    n if n < 20 -> glider()
    n if n < 40 -> r_pentomino()
    n if n < 60 -> pulsar()
    n if n < 80 -> lwss()
    _ -> pentadecathlon()
  }
  Board(alive: set.from_list(cells))
}

pub fn empty() -> Board {
  Board(alive: set.new())
}

fn glider() -> List(Cell) {
  [#(3, 2), #(4, 3), #(2, 4), #(3, 4), #(4, 4)]
}

fn r_pentomino() -> List(Cell) {
  let cx = 12
  let cy = 12
  [#(cx, cy - 1), #(cx + 1, cy - 1), #(cx - 1, cy), #(cx, cy), #(cx, cy + 1)]
}

fn lwss() -> List(Cell) {
  let x = 4
  let y = 11
  [
    #(x + 1, y),
    #(x + 4, y),
    #(x, y + 1),
    #(x, y + 2),
    #(x + 4, y + 2),
    #(x, y + 3),
    #(x + 1, y + 3),
    #(x + 2, y + 3),
    #(x + 3, y + 3),
  ]
}

fn pentadecathlon() -> List(Cell) {
  let cx = 12
  let cy = 12
  [
    #(cx - 4, cy),
    #(cx - 3, cy),
    #(cx - 2, cy - 1),
    #(cx - 2, cy + 1),
    #(cx - 1, cy),
    #(cx, cy),
    #(cx + 1, cy),
    #(cx + 2, cy),
    #(cx + 3, cy - 1),
    #(cx + 3, cy + 1),
    #(cx + 4, cy),
    #(cx + 5, cy),
  ]
}

fn pulsar() -> List(Cell) {
  let cx = 12
  let cy = 12
  let quadrant = [
    #(2, 1), #(3, 1), #(4, 1),
    #(1, 2), #(1, 3), #(1, 4),
    #(6, 2), #(6, 3), #(6, 4),
    #(2, 6), #(3, 6), #(4, 6),
  ]
  list.flat_map(quadrant, fn(p) {
    let #(dx, dy) = p
    [
      #(cx + dx, cy + dy),
      #(cx - dx, cy + dy),
      #(cx + dx, cy - dy),
      #(cx - dx, cy - dy),
    ]
  })
}

// ── Editing ───────────────────────────────────────────────────────────────────

/// Convert a world coordinate (-500..500) to a grid cell in 0..grid_n-1.
pub fn point_to_cell(p: Point) -> Cell {
  let gx = float.truncate({ p.x +. 500.0 } /. cell_size)
  let gy = float.truncate({ p.y +. 500.0 } /. cell_size)
  #(int.clamp(gx, min: 0, max: grid_n - 1), int.clamp(gy, min: 0, max: grid_n - 1))
}

/// Add a list of world points as live cells on the board.
pub fn paint_points(board: Board, points: List(Point)) -> Board {
  let alive =
    list.fold(points, board.alive, fn(acc, p) {
      set.insert(acc, point_to_cell(p))
    })
  Board(alive: alive)
}

// ── Simulation ────────────────────────────────────────────────────────────────

fn wrap(i: Int) -> Int {
  case i < 0 {
    True -> i + grid_n
    False ->
      case i >= grid_n {
        True -> i - grid_n
        False -> i
      }
  }
}

fn neighbors(cell: Cell) -> List(Cell) {
  let #(x, y) = cell
  let l = wrap(x - 1)
  let r = wrap(x + 1)
  let u = wrap(y - 1)
  let d = wrap(y + 1)
  [#(l, u), #(x, u), #(r, u), #(l, y), #(r, y), #(l, d), #(x, d), #(r, d)]
}

pub fn step(board: Board) -> Board {
  let counts =
    set.fold(board.alive, dict.new(), fn(acc, cell) {
      list.fold(neighbors(cell), acc, fn(d, nb) {
        dict.upsert(d, nb, fn(existing) {
          case existing {
            Some(k) -> k + 1
            None -> 1
          }
        })
      })
    })
  let next_alive =
    dict.fold(counts, set.new(), fn(acc, cell, k) {
      case k == 3 || { k == 2 && set.contains(board.alive, cell) } {
        True -> set.insert(acc, cell)
        False -> acc
      }
    })
  Board(alive: next_alive)
}

/// Advance the board to where it is at `clock_tenths` on the canvas clock.
pub fn board_at(board: Board, clock_tenths: Float) -> Board {
  let raw = float.truncate(clock_tenths /. frame_tenths)
  let steps = int.clamp(raw, min: 0, max: frame_count - 1)
  list.fold(list.repeat(Nil, steps), board, fn(b, _) { step(b) })
}

/// Advance the board by one full rendered batch (`frame_count` generations).
pub fn advance_batch(board: Board) -> Board {
  list.fold(list.repeat(Nil, frame_count), board, fn(b, _) { step(b) })
}

// ── Rendering ─────────────────────────────────────────────────────────────────

pub fn to_render_paths(board: Board) -> List(TimedPath) {
  frames(board, 0)
}

fn frames(board: Board, frame: Int) -> List(TimedPath) {
  case frame == frame_count {
    True -> []
    False ->
      list.append(
        draw_frame(board, frame),
        frames(step(board), frame + 1),
      )
  }
}

fn draw_frame(board: Board, frame: Int) -> List(TimedPath) {
  let t = int.to_float(frame) *. frame_tenths
  let until = case frame == frame_count - 1 {
    True -> -1.0
    False -> t +. frame_tenths
  }
  set.to_list(board.alive)
  |> list.map(fn(cell) {
    let #(gx, gy) = cell
    let x0 = int.to_float(gx) *. cell_size -. 500.0
    let y0 = int.to_float(gy) *. cell_size -. 500.0
    let x1 = x0 +. cell_size
    let y1 = y0 +. cell_size
    TimedPath(
      points: [Point(x0, y0), Point(x1, y0), Point(x1, y1), Point(x0, y1)],
      thickness: 1.0,
      color: "#ffffff",
      start: t,
      end: t,
      until: until,
      fill: True,
    )
  })
}
