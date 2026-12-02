//// The drawings that a browser with no saved library starts with: each one's
//// name and source.

pub const all = [
  #(
    "fan",
    "fn draw(shape_slider: Int) -> List(Path) {
  fan(30, Point(-200, -200))
}

fn fan(n: Int, start: Point) -> List(Path) {
  case n > 0 {
    True -> [Path(Line(start, Point(n * 10, 200)), 0, 30, 3), ..fan(n - 1, start)]
    False -> []
  }
}
",
  ),
  #(
    "square_spiral",
    "fn draw(shape_slider: Int) -> List(Path) {
  let turns = 20 + shape_slider / 4
  spiral(Point(0, 0), Point(1, 0), 0, turns)
}

fn spiral(p: Point, d: Point, i: Int, n: Int) -> List(Path) {
  case i == n {
    True -> []
    False -> {
      let len = { i / 2 + 1 } * 24
      let q = Point(p.x + d.x * len, p.y + d.y * len)
      [
        Path(Line(p, q), i * 3, i * 3 + 3, 3),
        ..spiral(q, Point(0 - d.y, d.x), i + 1, n)
      ]
    }
  }
}
",
  ),
  #(
    "string_art",
    "fn draw(shape_slider: Int) -> List(Path) {
  let n = 8 + shape_slider / 10
  list.flatten([
    quadrant(1, 1, n, 0),
    quadrant(-1, 1, n, n + 1),
    quadrant(-1, -1, n, { n + 1 } * 2),
    quadrant(1, -1, n, { n + 1 } * 3),
  ])
}

fn quadrant(sx: Int, sy: Int, n: Int, base: Int) -> List(Path) {
  strings(0, sx, sy, n, base)
}

fn strings(i: Int, sx: Int, sy: Int, n: Int, base: Int) -> List(Path) {
  case i > n {
    True -> []
    False -> {
      let a = Point(sx * 420 * i / n, 0)
      let b = Point(0, sy * 420 * { n - i } / n)
      let t = { base + i } * 2
      [Path(Line(a, b), t, t + 8, 2), ..strings(i + 1, sx, sy, n, base)]
    }
  }
}
",
  ),
  #(
    "tree",
    "fn draw(shape_slider: Int) -> List(Path) {
  let depth = 4 + shape_slider / 20
  branch(Point(0, 420), Point(0, -220), 0, depth)
}

fn branch(p: Point, d: Point, level: Int, depth: Int) -> List(Path) {
  case level == depth {
    True -> []
    False -> {
      let q = Point(p.x + d.x, p.y + d.y)
      let left = Point({ d.x - d.y } / 2, { d.y + d.x } / 2)
      let right = Point({ d.x + d.y } / 2, { d.y - d.x } / 2)
      [
        Path(Line(p, q), level * 4, level * 4 + 4, depth - level),
        ..list.append(
          branch(q, left, level + 1, depth),
          branch(q, right, level + 1, depth),
        )
      ]
    }
  }
}
",
  ),
  #(
    "random_walk",
    "fn draw(shape_slider: Int) -> List(Path) {
  let steps = 20 + shape_slider * 4
  walk(Point(0, 0), 137, 0, steps)
}

fn walk(p: Point, seed: Int, i: Int, total: Int) -> List(Path) {
  case i >= total {
    True -> []
    False -> {
      let next_seed = { seed * 75 + 74 } % 65537
      let dir = next_seed % 4
      let q = step_point(p, dir, 26)
      [
        Path(Line(p, q), i, i + 2, 3),
        ..walk(q, next_seed, i + 1, total)
      ]
    }
  }
}

fn step_point(p: Point, dir: Int, size: Int) -> Point {
  let dx = case dir == 0 {
    True -> size
    False ->
      case dir == 1 {
        True -> 0 - size
        False -> 0
      }
  }
  let dy = case dir == 2 {
    True -> size
    False ->
      case dir == 3 {
        True -> 0 - size
        False -> 0
      }
  }
  Point(clamp(p.x + dx, -460, 460), clamp(p.y + dy, -460, 460))
}

fn clamp(v: Int, lo: Int, hi: Int) -> Int {
  case v < lo {
    True -> lo
    False ->
      case v > hi {
        True -> hi
        False -> v
      }
  }
}
",
  ),
]
