//// Physics playground for both Magnetic and Gravity modes.
//// Drawings (either imported from code mode or free-drawn) are represented as
//// rigid line segments (Rods) whose touching endpoints are linked by Joints.
//// A joint-strength slider (0..100) and a stuck/unstuck toggle control whether
//// joints stay rigidly locked (100), behave like floppy springs (1..99), or
//// detach completely (0 / unstuck).

import gleam/dict.{type Dict}
import gleam/float
import gleam/int
import gleam/list
import gleam/result
import gleam/set.{type Set}
import render.{type TimedPath, TimedPath}
import shape.{type Path, type Point, Line, Point}

// ── Model ─────────────────────────────────────────────────────────────────────

pub type PhysicsKind {
  Magnetic
  Gravity
}

pub type Node {
  Node(
    id: Int,
    x: Float,
    y: Float,
    vx: Float,
    vy: Float,
    charge: Float,
    mass: Float,
  )
}

pub type Rod {
  Rod(a: Int, b: Int, len: Float, color: String)
}

pub type Joint {
  Joint(a: Int, b: Int, bend: #(Float, Float))
}

/// A fixed point charge (Magnetic: + source / - sink) or gravity well
/// (Gravity: + attractor / - repulsor).
pub type Charge {
  Charge(x: Float, y: Float, q: Float)
}

pub type Scene {
  Scene(
    // The shape each node had when its piece became rigid (joint strength 100).
    // Empty whenever the pieces are not rigid.
    rest: Dict(Int, #(Float, Float)),
    // The rigid bodies, as lists of node ids. Computed when `rest` is captured.
    groups: List(List(Int)),
    nodes: Dict(Int, Node),
    rods: List(Rod),
    joints: List(Joint),
    charges: List(Charge),
    next_id: Int,
  )
}

// ── Tuning ────────────────────────────────────────────────────────────────────

const coupling = 80000.0

/// Strength of the push between two segments of a magnetic drawing.
const rod_coupling = 6000.0

/// Joint stiffness at strength 1: low enough to flex, but never let go.

const softening = 25.0

const charge_magnitude = 4.0

const dt = 0.03

const substeps_per_frame = 2

const frame_count = 200

const frame_tenths = 0.3

const damping = 0.992

const wall = 500.0

const pos_body_color = "#ffb4b4"

const neg_body_color = "#b4d2ff"

const grav_body_color = "#ffe6a8"

const needle_color = "rgba(180, 215, 255, 0.32)"

const grav_needle_color = "rgba(255, 225, 160, 0.32)"

const source_color = "#ff7a7a"

const source_halo_color = "rgba(255, 122, 122, 0.25)"

const sink_color = "#7ab8ff"

const sink_halo_color = "rgba(122, 176, 255, 0.25)"

const well_color = "#ffd166"

const well_halo_color = "rgba(255, 209, 102, 0.25)"

// ── Building the scene ────────────────────────────────────────────────────────

pub fn empty_scene() -> Scene {
  Scene(
    rest: dict.new(),
    groups: [],
    nodes: dict.new(),
    rods: [],
    joints: [],
    charges: [],
    next_id: 0,
  )
}

pub fn is_empty(scene: Scene) -> Bool {
  scene.rods == []
}

/// The larger side of a stroke's bounding box. A click is nearly zero.
pub fn stroke_size(stroke: List(Point)) -> Float {
  let #(x0, x1) = bounds(list.map(stroke, fn(p) { p.x }))
  let #(y0, y1) = bounds(list.map(stroke, fn(p) { p.y }))
  float.max(x1 -. x0, y1 -. y0)
}

fn bounds(xs: List(Float)) -> #(Float, Float) {
  case xs {
    [] -> #(0.0, 0.0)
    [first, ..rest] ->
      list.fold(rest, #(first, first), fn(acc, x) {
        #(float.min(acc.0, x), float.max(acc.1, x))
      })
  }
}

/// A source/well (positive) or sink/repulsor (negative) at (x, y).
pub fn charge_at(x: Float, y: Float, negative: Bool) -> Charge {
  case negative {
    True -> Charge(x: x, y: y, q: 0.0 -. charge_magnitude)
    False -> Charge(x: x, y: y, q: charge_magnitude)
  }
}

/// Randomly assign each rod (and its endpoints) a positive or negative charge
/// and matching color.
pub fn randomize_charges(scene: Scene) -> Scene {
  let #(nodes, rods) =
    list.fold(scene.rods, #(scene.nodes, []), fn(acc, r) {
      let #(ns, rs) = acc
      let q = case float.random() <. 0.5 {
        True -> -1.0
        False -> 1.0
      }
      let color = body_color(q, Magnetic)
      let ns = case dict.get(ns, r.a) {
        Ok(n) -> dict.insert(ns, r.a, Node(..n, charge: q))
        Error(Nil) -> ns
      }
      let ns = case dict.get(ns, r.b) {
        Ok(n) -> dict.insert(ns, r.b, Node(..n, charge: q))
        Error(Nil) -> ns
      }
      #(ns, [Rod(..r, color: color), ..rs])
    })
  Scene(..scene, nodes: nodes, rods: list.reverse(rods))
}

/// Add a free-drawn stroke as a chain of rods linked by joints.
pub fn add_stroke(
  scene: Scene,
  stroke: List(Point),
  charge: Float,
  kind: PhysicsKind,
) -> Scene {
  let color = body_color(charge, kind)
  // Downsample long free-drawn strokes so each rod is a clean segment.
  let pts = downsample(stroke, 18.0)
  let segs = pairs(pts)
  let mass = float.max(1.0, stroke_size(stroke) /. 120.0)
  add_segments(scene, segs, charge, mass, color)
}

/// Import a code-mode drawing (List(Path)) as rods linked by joints wherever
/// segments touch.
pub fn add_paths(
  scene: Scene,
  paths: List(Path),
  charge: Float,
  kind: PhysicsKind,
) -> Scene {
  let color = body_color(charge, kind)
  let segs =
    list.map(paths, fn(p) {
      case p.shape {
        Line(a, b) -> #(a, b)
      }
    })
  add_segments(scene, segs, charge, 1.5, color)
}

fn body_color(charge: Float, kind: PhysicsKind) -> String {
  case kind {
    Gravity -> grav_body_color
    Magnetic ->
      case charge >=. 0.0 {
        True -> pos_body_color
        False -> neg_body_color
      }
  }
}

/// Recolor every rod for the target physics mode and clear placed sources/wells.
pub fn adapt_mode(scene: Scene, kind: PhysicsKind) -> Scene {
  let rods =
    list.map(scene.rods, fn(r) {
      let charge = case dict.get(scene.nodes, r.a) {
        Ok(n) -> n.charge
        Error(_) -> 1.0
      }
      Rod(..r, color: body_color(charge, kind))
    })
  Scene(..scene, rods: rods, charges: [])
}

fn downsample(points: List(Point), min_dist: Float) -> List(Point) {
  case points {
    [] -> []
    [first, ..rest] -> {
      let min_sq = min_dist *. min_dist
      let #(kept, _) =
        list.fold(rest, #([first], first), fn(acc, p) {
          let #(ks, prev) = acc
          let dx = p.x -. prev.x
          let dy = p.y -. prev.y
          case dx *. dx +. dy *. dy >=. min_sq {
            True -> #([p, ..ks], p)
            False -> acc
          }
        })
      list.reverse(kept)
    }
  }
}

fn pairs(points: List(Point)) -> List(#(Point, Point)) {
  case points {
    [a, b, ..rest] -> [#(a, b), ..pairs([b, ..rest])]
    _ -> []
  }
}

fn add_segments(
  scene: Scene,
  segs: List(#(Point, Point)),
  charge: Float,
  mass: Float,
  color: String,
) -> Scene {
  // Create two nodes + one rod per segment, then link any endpoints from these
  // new segments that start within 3 world units of each other.
  let #(nodes, rods, next_id, new_ids) =
    list.fold(segs, #(scene.nodes, scene.rods, scene.next_id, []), fn(acc, seg) {
      let #(ns, rs, id, created) = acc
      let #(a, b) = seg
      let dx = b.x -. a.x
      let dy = b.y -. a.y
      let len = result.unwrap(float.square_root(dx *. dx +. dy *. dy), 1.0)
      case len <. 0.5 {
        True -> acc
        False -> {
          let na = Node(id, a.x, a.y, 0.0, 0.0, charge, mass)
          let nb = Node(id + 1, b.x, b.y, 0.0, 0.0, charge, mass)
          let ns = ns |> dict.insert(id, na) |> dict.insert(id + 1, nb)
          let rod = Rod(id, id + 1, len, color)
          #(ns, [rod, ..rs], id + 2, [na, nb, ..created])
        }
      }
    })
  let new_joints = find_joints(new_ids, nodes, [])
  // The drawing's topology changed, so any remembered rigid shape is stale.
  Scene(
    rest: dict.new(),
    groups: [],
    nodes: nodes,
    rods: rods,
    joints: list.append(new_joints, scene.joints),
    charges: scene.charges,
    next_id: next_id,
  )
}

// Link pairs of nodes that start at the same point (within 3 world units).
// To keep branching junctions fast, each node links to the first matching node.
fn find_joints(
  nodes: List(Node),
  all: Dict(Int, Node),
  acc: List(Joint),
) -> List(Joint) {
  case nodes {
    [] -> acc
    [n, ..rest] -> {
      let match =
        list.find(rest, fn(other) {
          let dx = n.x -. other.x
          let dy = n.y -. other.y
          dx *. dx +. dy *. dy <=. 9.0
        })
      let acc = case match {
        Ok(other) -> [Joint(n.id, other.id, joint_bend(all, n, other)), ..acc]
        Error(Nil) -> acc
      }
      find_joints(rest, all, acc)
    }
  }
}

// ── Physics ───────────────────────────────────────────────────────────────────

fn pair_force(
  x1: Float,
  y1: Float,
  q1: Float,
  x2: Float,
  y2: Float,
  q2: Float,
  kind: PhysicsKind,
) -> #(Float, Float) {
  let dx = x1 -. x2
  let dy = y1 -. y2
  let dist2 = dx *. dx +. dy *. dy +. softening *. softening
  let dist = result.unwrap(float.square_root(dist2), 1.0)
  // Magnetic: like repels, unlike attracts (+q1*q2 pushes apart).
  // Gravity: positive well attracts (-q2 pulls toward well); negative repels.
  let sign = case kind {
    Magnetic -> q1 *. q2
    Gravity -> 0.0 -. q2
  }
  let f = coupling *. sign /. { dist2 *. dist }
  #(f *. dx, f *. dy)
}

fn field_at(
  x: Float,
  y: Float,
  q: Float,
  charges: List(Charge),
  kind: PhysicsKind,
) -> #(Float, Float) {
  list.fold(charges, #(0.0, 0.0), fn(acc, c) {
    let #(fx, fy) = pair_force(x, y, q, c.x, c.y, c.q, kind)
    #(acc.0 +. fx, acc.1 +. fy)
  })
}

fn bounce(p: Float, v: Float) -> #(Float, Float) {
  case p >. wall || p <. 0.0 -. wall {
    True -> #(float.clamp(p, 0.0 -. wall, wall), 0.0 -. v *. 0.7)
    False -> #(p, v)
  }
}

fn substep(
  scene: Scene,
  kind: PhysicsKind,
  joint_strength: Int,
  wind: Int,
  groups: List(List(Int)),
) -> Scene {
  // 1. Apply external charge/gravity/wind forces + velocity integration.
  let wind_f = case kind {
    Gravity -> int.to_float(wind) *. 3.0
    Magnetic -> 0.0
  }
  let nodes =
    dict.map_values(scene.nodes, fn(_id, n) {
      let #(fx, fy) = field_at(n.x, n.y, n.charge, scene.charges, kind)
      let fx = fx +. wind_f *. n.mass
      // Gentle downward pull in Gravity mode when no wells are placed.
      let fy = case kind, scene.charges {
        Gravity, [] -> fy +. 120.0 *. n.mass
        _, _ -> fy
      }
      let vx = { n.vx +. fx /. n.mass *. dt } *. damping
      let vy = { n.vy +. fy /. n.mass *. dt } *. damping
      let #(x, vx) = bounce(n.x +. vx *. dt, vx)
      let #(y, vy) = bounce(n.y +. vy *. dt, vy)
      Node(..n, x: x, y: y, vx: vx, vy: vy)
    })

  // 2. Below full strength, joints are springs (strength 0 means no joints).
  let nodes = case joint_strength > 0 && joint_strength < 100 {
    True -> bend_joints(nodes, scene.joints, bend_stiffness(joint_strength))
    False -> nodes
  }

  // 3. Below full strength, each rod keeps its own length (2 passes).
  // 4. At full strength, each connected piece is one rigid body.
  let nodes = case joint_strength >= 100 {
    True -> rigid_nodes(nodes, groups, scene.rest)
    False -> {
      let nodes = relax_rods(nodes, scene.rods)
      let nodes = relax_rods(nodes, scene.rods)
      // Joints never open while they are on: their two ends meet exactly.
      case joint_strength > 0 {
        True -> weld_joints(nodes, scene.joints)
        False -> nodes
      }
    }
  }

  Scene(..scene, nodes: nodes)
}

// Every node belongs to exactly one rod, and the two ends of a rod are added as
// a pair of consecutive ids, so a node's rod partner is its id one up or down.
fn partner_id(id: Int) -> Int {
  case int.is_even(id) {
    True -> id + 1
    False -> id - 1
  }
}

// The drawn angle at a joint: the angle between the two rods that meet there,
// as #(cos, signed sin). Bending the joint is resisted toward this angle.
fn joint_bend(all: Dict(Int, Node), a: Node, b: Node) -> #(Float, Float) {
  case dict.get(all, partner_id(a.id)), dict.get(all, partner_id(b.id)) {
    Ok(fa), Ok(fb) -> {
      let ux = fa.x -. a.x
      let uy = fa.y -. a.y
      let vx = fb.x -. b.x
      let vy = fb.y -. b.y
      let len = result.unwrap(float.square_root(ux *. ux +. uy *. uy), 0.0)
        *. result.unwrap(float.square_root(vx *. vx +. vy *. vy), 0.0)
      case len <. 0.000001 {
        True -> #(1.0, 0.0)
        False -> #(
          { ux *. vx +. uy *. vy } /. len,
          { ux *. vy -. uy *. vx } /. len,
        )
      }
    }
    _, _ -> #(1.0, 0.0)
  }
}

/// Bending springs: each joint pulls its two rods back toward the drawn angle
/// between them, by a fraction `k` of the error per substep. Only the far ends
/// move, so the joint itself stays put.
fn bend_joints(
  nodes: Dict(Int, Node),
  joints: List(Joint),
  k: Float,
) -> Dict(Int, Node) {
  list.fold(joints, nodes, fn(ns, j) {
    case
      dict.get(ns, j.a),
      dict.get(ns, j.b),
      dict.get(ns, partner_id(j.a)),
      dict.get(ns, partner_id(j.b))
    {
      Ok(a), Ok(b), Ok(fa), Ok(fb) -> {
        let #(c, s) = j.bend
        let ux = fa.x -. a.x
        let uy = fa.y -. a.y
        let vx = fb.x -. b.x
        let vy = fb.y -. b.y
        let lu = result.unwrap(float.square_root(ux *. ux +. uy *. uy), 0.0)
        let lv = result.unwrap(float.square_root(vx *. vx +. vy *. vy), 0.0)
        case lu <. 0.001 || lv <. 0.001 {
          True -> ns
          False -> {
            let uhx = ux /. lu
            let uhy = uy /. lu
            let vhx = vx /. lv
            let vhy = vy /. lv
            // Where the second rod should point, and where the first should.
            let tvx = c *. uhx -. s *. uhy
            let tvy = c *. uhy +. s *. uhx
            let thx = c *. vhx +. s *. vhy
            let thy = c *. vhy -. s *. vhx
            let dax = { thx *. lu -. ux } *. k *. 0.5
            let day = { thy *. lu -. uy } *. k *. 0.5
            let dbx = { tvx *. lv -. vx } *. k *. 0.5
            let dby = { tvy *. lv -. vy } *. k *. 0.5
            ns
            |> dict.insert(
              partner_id(j.a),
              Node(..fa, x: fa.x +. dax, y: fa.y +. day),
            )
            |> dict.insert(
              partner_id(j.b),
              Node(..fb, x: fb.x +. dbx, y: fb.y +. dby),
            )
          }
        }
      }
      _, _, _, _ -> ns
    }
  })
}

/// How hard joints resist bending below full strength: floppy at 1, stiff at 99.
fn bend_stiffness(strength: Int) -> Float {
  let t = int.to_float(strength - 1) /. 98.0
  0.002 +. 0.2 *. t *. t
}

/// Weld joints together: every group of nodes linked by joints is moved to the
/// group's average position and shares one velocity. The ends can still swing
/// around each other, but they never come apart, even where three or more meet.
fn weld_joints(nodes: Dict(Int, Node), joints: List(Joint)) -> Dict(Int, Node) {
  let adj =
    list.fold(joints, dict.new(), fn(d, j) {
      d |> add_neighbor(j.a, j.b) |> add_neighbor(j.b, j.a)
    })
  let #(clusters, _) =
    list.fold(
      list.flat_map(joints, fn(j) { [j.a, j.b] }),
      #([], set.new()),
      fn(acc, id) {
        let #(cs, seen) = acc
        case set.contains(seen, id) {
          True -> acc
          False -> {
            let #(comp, seen) = flood([id], adj, set.insert(seen, id), [])
            #([comp, ..cs], seen)
          }
        }
      },
    )
  list.fold(clusters, nodes, fn(ns, comp) {
    let members = list.filter_map(comp, fn(id) { dict.get(ns, id) })
    let count = int.to_float(list.length(members))
    let #(sx, sy, svx, svy) =
      list.fold(members, #(0.0, 0.0, 0.0, 0.0), fn(acc, n) {
        let #(a, b, c, d) = acc
        #(a +. n.x, b +. n.y, c +. n.vx, d +. n.vy)
      })
    let mx = sx /. count
    let my = sy /. count
    let vx = svx /. count
    let vy = svy /. count
    list.fold(comp, ns, fn(acc, id) {
      case dict.get(acc, id) {
        Ok(n) -> dict.insert(acc, id, Node(..n, x: mx, y: my, vx: vx, vy: vy))
        Error(_) -> acc
      }
    })
  })
}

fn relax_rods(nodes: Dict(Int, Node), rods: List(Rod)) -> Dict(Int, Node) {
  list.fold(rods, nodes, fn(ns, r) {
    case dict.get(ns, r.a), dict.get(ns, r.b) {
      Ok(a), Ok(b) -> {
        let dx = b.x -. a.x
        let dy = b.y -. a.y
        let dist = result.unwrap(float.square_root(dx *. dx +. dy *. dy), 1.0)
        case dist <. 0.001 {
          True -> ns
          False -> {
            let diff = { dist -. r.len } /. dist *. 0.5
            let cx = dx *. diff
            let cy = dy *. diff
            ns
            |> dict.insert(r.a, Node(..a, x: a.x +. cx, y: a.y +. cy))
            |> dict.insert(r.b, Node(..b, x: b.x -. cx, y: b.y -. cy))
          }
        }
      }
      _, _ -> ns
    }
  })
}

fn advance(
  scene: Scene,
  kind: PhysicsKind,
  joint_strength: Int,
  wind: Int,
) -> Scene {
  let scene = case kind {
    Magnetic -> rod_repulsion(scene)
    Gravity -> scene
  }
  // Rigid pieces remember their shape. Anything else forgets it, so the next
  // time the joints go fully stiff they start from wherever the pieces are.
  let scene = case joint_strength >= 100 {
    True -> capture_rest(scene)
    False -> Scene(..scene, rest: dict.new(), groups: [])
  }
  let groups = case joint_strength >= 100 {
    True -> scene.groups
    False -> []
  }
  list.fold(list.repeat(Nil, substeps_per_frame), scene, fn(s, _) {
    substep(s, kind, joint_strength, wind, groups)
  })
}

/// Remember the current shape of every node, if nothing is remembered yet, and
/// work out which nodes form one rigid body.
fn capture_rest(scene: Scene) -> Scene {
  case dict.is_empty(scene.rest) {
    True -> {
      let rest = dict.map_values(scene.nodes, fn(_id, n) { #(n.x, n.y) })
      let shaped = Scene(..scene, rest: rest)
      Scene(..shaped, groups: rigid_groups(shaped))
    }
    False -> scene
  }
}

/// Pieces are rigid together when they are linked: a rod's two ends, a joint,
/// or two rods that touch or cross (judged on the remembered shape).
fn rigid_groups(scene: Scene) -> List(List(Int)) {
  let rods =
    list.filter_map(scene.rods, fn(r) {
      case dict.get(scene.rest, r.a), dict.get(scene.rest, r.b) {
        Ok(p), Ok(q) -> Ok(#(r, p, q))
        _, _ -> Error(Nil)
      }
    })
  let adj =
    list.fold(rods, dict.new(), fn(d, entry) {
      let #(r, _, _) = entry
      d |> add_neighbor(r.a, r.b) |> add_neighbor(r.b, r.a)
    })
  let adj =
    list.fold(scene.joints, adj, fn(d, j) {
      d |> add_neighbor(j.a, j.b) |> add_neighbor(j.b, j.a)
    })
  let adj = touching_links(rods, adj)
  let #(groups, _) =
    list.fold(dict.keys(scene.nodes), #([], set.new()), fn(acc, id) {
      let #(gs, seen) = acc
      case set.contains(seen, id) {
        True -> acc
        False -> {
          let #(comp, seen) = flood([id], adj, set.insert(seen, id), [])
          #([comp, ..gs], seen)
        }
      }
    })
  groups
}

// Link every pair of rods that touch or cross by one end of each.
fn touching_links(
  rods: List(#(Rod, #(Float, Float), #(Float, Float))),
  adj: Dict(Int, List(Int)),
) -> Dict(Int, List(Int)) {
  case rods {
    [] -> adj
    [#(r, p, q), ..rest] -> {
      let adj =
        list.fold(rest, adj, fn(d, other) {
          let #(s, u, v) = other
          case segments_touch(p, q, u, v) {
            True -> d |> add_neighbor(r.a, s.a) |> add_neighbor(s.a, r.a)
            False -> d
          }
        })
      touching_links(rest, adj)
    }
  }
}

// True when segment pq and segment uv touch or cross, including a corner that
// lands in the middle of the other segment.
fn segments_touch(
  p: #(Float, Float),
  q: #(Float, Float),
  u: #(Float, Float),
  v: #(Float, Float),
) -> Bool {
  let boxes_overlap =
    float.min(p.0, q.0) <=. float.max(u.0, v.0)
    && float.min(u.0, v.0) <=. float.max(p.0, q.0)
    && float.min(p.1, q.1) <=. float.max(u.1, v.1)
    && float.min(u.1, v.1) <=. float.max(p.1, q.1)
  let side_pq = side(orient(p, q, u)) * side(orient(p, q, v))
  let side_uv = side(orient(u, v, p)) * side(orient(u, v, q))
  boxes_overlap && side_pq <= 0 && side_uv <= 0
}

// Which side of a line a point is on: 1, -1, or 0 when it is on the line.
fn side(x: Float) -> Int {
  case float.absolute_value(x) <. 0.000001 {
    True -> 0
    False ->
      case x >. 0.0 {
        True -> 1
        False -> -1
      }
  }
}

fn orient(a: #(Float, Float), b: #(Float, Float), c: #(Float, Float)) -> Float {
  { b.0 -. a.0 } *. { c.1 -. a.1 } -. { b.1 -. a.1 } *. { c.0 -. a.0 }
}

fn add_neighbor(
  d: Dict(Int, List(Int)),
  from: Int,
  to: Int,
) -> Dict(Int, List(Int)) {
  let existing = result.unwrap(dict.get(d, from), [])
  dict.insert(d, from, [to, ..existing])
}

// Depth-first search over the joint graph, collecting one connected piece.
fn flood(
  stack: List(Int),
  adj: Dict(Int, List(Int)),
  seen: Set(Int),
  acc: List(Int),
) -> #(List(Int), Set(Int)) {
  case stack {
    [] -> #(acc, seen)
    [x, ..rest] -> {
      let nbrs = result.unwrap(dict.get(adj, x), [])
      let #(stack2, seen2) =
        list.fold(nbrs, #(rest, seen), fn(st, n) {
          let #(s, sn) = st
          case set.contains(sn, n) {
            True -> st
            False -> #([n, ..s], set.insert(sn, n))
          }
        })
      flood(stack2, adj, seen2, [x, ..acc])
    }
  }
}

/// Move each piece as one rigid body. Its nodes keep the shape they had when the
/// piece became rigid, rotated and translated as a whole: the piece's centre of
/// mass moves by the average of its nodes' motion, and its angle comes from the
/// best rotation that matches the remembered shape to the current one.
fn rigid_nodes(
  nodes: Dict(Int, Node),
  groups: List(List(Int)),
  rest: Dict(Int, #(Float, Float)),
) -> Dict(Int, Node) {
  list.fold(groups, nodes, fn(ns, group) {
    let members =
      list.filter_map(group, fn(id) {
        case dict.get(ns, id), dict.get(rest, id) {
          Ok(n), Ok(r) -> Ok(#(id, n, r))
          _, _ -> Error(Nil)
        }
      })
    case members {
      [] -> ns
      _ -> {
        let total =
          list.fold(members, 0.0, fn(acc, m) {
            let #(_, n, _) = m
            acc +. n.mass
          })
        let #(cx, cy, vx, vy, rx0, ry0) =
          list.fold(members, #(0.0, 0.0, 0.0, 0.0, 0.0, 0.0), fn(acc, m) {
            let #(_, n, r) = m
            let #(a, b, c, d, e, f) = acc
            let w = n.mass /. total
            #(
              a +. w *. n.x,
              b +. w *. n.y,
              c +. w *. n.vx,
              d +. w *. n.vy,
              e +. w *. r.0,
              f +. w *. r.1,
            )
          })
        // Best-fit rotation from the remembered shape to the current one.
        let #(dot, cross) =
          list.fold(members, #(0.0, 0.0), fn(acc, m) {
            let #(_, n, r) = m
            let #(dt_sum, cr_sum) = acc
            let qx = r.0 -. rx0
            let qy = r.1 -. ry0
            let px = n.x -. cx
            let py = n.y -. cy
            #(
              dt_sum +. n.mass *. { qx *. px +. qy *. py },
              cr_sum +. n.mass *. { qx *. py -. qy *. px },
            )
          })
        let norm =
          result.unwrap(float.square_root(dot *. dot +. cross *. cross), 0.0)
        let #(cos_t, sin_t) = case norm <. 0.000000001 {
          True -> #(1.0, 0.0)
          False -> #(dot /. norm, cross /. norm)
        }
        list.fold(members, ns, fn(acc, m) {
          let #(id, n, r) = m
          let qx = r.0 -. rx0
          let qy = r.1 -. ry0
          dict.insert(
            acc,
            id,
            Node(
              ..n,
              x: cx +. cos_t *. qx -. sin_t *. qy,
              y: cy +. sin_t *. qx +. cos_t *. qy,
              vx: vx,
              vy: vy,
            ),
          )
        })
      }
    }
  })
}



/// Segments of a magnetic drawing push on each other by polarity: like charges
/// repel, unlike charges attract. This is what makes unstuck pieces fly apart.
/// Each rod acts through its midpoint, and the impulse is shared by its nodes.
fn rod_repulsion(scene: Scene) -> Scene {
  let infos =
    list.filter_map(scene.rods, fn(r) {
      case dict.get(scene.nodes, r.a), dict.get(scene.nodes, r.b) {
        Ok(a), Ok(b) ->
          Ok(#(
            r,
            { a.x +. b.x } /. 2.0,
            { a.y +. b.y } /. 2.0,
            a.charge,
            { a.mass +. b.mass } /. 2.0,
          ))
        _, _ -> Error(Nil)
      }
    })
  let frame_time = dt *. int.to_float(substeps_per_frame)
  let nodes =
    list.fold(infos, scene.nodes, fn(ns, info) {
      let #(r, mx, my, q, m) = info
      let #(fx, fy) =
        list.fold(infos, #(0.0, 0.0), fn(acc, other) {
          let #(ro, ox, oy, oq, _) = other
          case ro.a == r.a {
            True -> acc
            False -> {
              let dx = mx -. ox
              let dy = my -. oy
              let d2 = dx *. dx +. dy *. dy +. softening *. softening
              let dist = result.unwrap(float.square_root(d2), 1.0)
              let f = rod_coupling *. q *. oq /. { d2 *. dist }
              #(acc.0 +. f *. dx, acc.1 +. f *. dy)
            }
          }
        })
      // Each node gets half the rod's impulse, scaled by its own mass.
      let kick = frame_time *. 0.5
      case dict.get(ns, r.a), dict.get(ns, r.b) {
        Ok(a), Ok(b) ->
          ns
          |> dict.insert(
            r.a,
            Node(
              ..a,
              vx: a.vx +. fx /. { m *. a.mass } *. kick,
              vy: a.vy +. fy /. { m *. a.mass } *. kick,
            ),
          )
          |> dict.insert(
            r.b,
            Node(
              ..b,
              vx: b.vx +. fx /. { m *. b.mass } *. kick,
              vy: b.vy +. fy /. { m *. b.mass } *. kick,
            ),
          )
        _, _ -> ns
      }
    })
  Scene(..scene, nodes: nodes)
}

// ── Rendering ─────────────────────────────────────────────────────────────────

pub fn scene_at(
  scene: Scene,
  clock_tenths: Float,
  kind: PhysicsKind,
  joint_strength: Int,
  wind: Int,
) -> Scene {
  let raw = float.truncate(clock_tenths /. frame_tenths)
  let steps = int.clamp(raw, min: 0, max: frame_count - 1)
  list.fold(list.repeat(Nil, steps), scene, fn(s, _) {
    advance(s, kind, joint_strength, wind)
  })
}

pub fn advance_batch(
  scene: Scene,
  kind: PhysicsKind,
  joint_strength: Int,
  wind: Int,
) -> Scene {
  list.fold(list.repeat(Nil, frame_count), scene, fn(s, _) {
    advance(s, kind, joint_strength, wind)
  })
}

pub fn to_render_paths(
  scene: Scene,
  kind: PhysicsKind,
  trails: Bool,
  joint_strength: Int,
  wind: Int,
) -> List(TimedPath) {
  let static_field = field_grid(scene.charges, kind)
  let charge_marks = list.flat_map(scene.charges, fn(c) { marks(c, kind) })
  let body_frames = frames(scene, 0, kind, trails, joint_strength, wind)
  list.flatten([static_field, body_frames, charge_marks])
}

fn frames(
  scene: Scene,
  frame: Int,
  kind: PhysicsKind,
  trails: Bool,
  joint_strength: Int,
  wind: Int,
) -> List(TimedPath) {
  case frame == frame_count {
    True -> []
    False ->
      list.append(
        draw_frame(scene, frame, trails),
        frames(
          advance(scene, kind, joint_strength, wind),
          frame + 1,
          kind,
          trails,
          joint_strength,
          wind,
        ),
      )
  }
}

fn draw_frame(scene: Scene, frame: Int, trails: Bool) -> List(TimedPath) {
  let t = int.to_float(frame) *. frame_tenths
  let until = case trails || frame == frame_count - 1 {
    True -> -1.0
    False -> t +. frame_tenths
  }
  list.filter_map(scene.rods, fn(r) {
    case dict.get(scene.nodes, r.a), dict.get(scene.nodes, r.b) {
      Ok(a), Ok(b) ->
        Ok(TimedPath(
          points: [Point(a.x, a.y), Point(b.x, b.y)],
          thickness: 3.0,
          color: r.color,
          start: t,
          end: t,
          until: until,
          fill: False,
        ))
      _, _ -> Error(Nil)
    }
  })
}

// 16×16 directional field arrows from fixed charges/wells.
fn field_grid(charges: List(Charge), kind: PhysicsKind) -> List(TimedPath) {
  let coords = [
    -468.75, -406.25, -343.75, -281.25, -218.75, -156.25, -93.75, -31.25,
    31.25, 93.75, 156.25, 218.75, 281.25, 343.75, 406.25, 468.75,
  ]
  let color = case kind {
    Magnetic -> needle_color
    Gravity -> grav_needle_color
  }
  list.flat_map(coords, fn(gx) {
    list.filter_map(coords, fn(gy) {
      let #(fx, fy) = field_at(gx, gy, 1.0, charges, kind)
      let mag = result.unwrap(float.square_root(fx *. fx +. fy *. fy), 0.0)
      case mag <. 0.01 {
        True -> Error(Nil)
        False -> {
          let ux = fx /. mag
          let uy = fy /. mag
          let half = 6.0 +. 11.0 *. mag /. { mag +. 30.0 }
          let tx = gx +. ux *. half
          let ty = gy +. uy *. half
          let bx = gx -. ux *. half
          let by = gy -. uy *. half
          let barb = 4.5
          let px = 0.0 -. uy
          let py = ux
          let lbx = tx -. ux *. barb +. px *. barb *. 0.6
          let lby = ty -. uy *. barb +. py *. barb *. 0.6
          let rbx = tx -. ux *. barb -. px *. barb *. 0.6
          let rby = ty -. uy *. barb -. py *. barb *. 0.6
          Ok(TimedPath(
            points: [
              Point(bx, by),
              Point(tx, ty),
              Point(lbx, lby),
              Point(tx, ty),
              Point(rbx, rby),
            ],
            thickness: 1.6,
            color: color,
            start: 0.0,
            end: 0.0,
            until: -1.0,
            fill: False,
          ))
        }
      }
    })
  })
}

fn marks(c: Charge, kind: PhysicsKind) -> List(TimedPath) {
  let is_pos = c.q >. 0.0
  let #(color, halo_color) = case kind, is_pos {
    Magnetic, True -> #(source_color, source_halo_color)
    Magnetic, False -> #(sink_color, sink_halo_color)
    Gravity, True -> #(well_color, well_halo_color)
    Gravity, False -> #(sink_color, sink_halo_color)
  }
  let halo =
    TimedPath(
      points: ring_points(c.x, c.y, 34.0),
      thickness: 3.0,
      color: halo_color,
      start: 0.0,
      end: 0.0,
      until: -1.0,
      fill: False,
    )
  let across =
    TimedPath(
      points: [Point(c.x -. 18.0, c.y), Point(c.x +. 18.0, c.y)],
      thickness: 5.0,
      color: color,
      start: 0.0,
      end: 0.0,
      until: -1.0,
      fill: False,
    )
  case is_pos {
    True -> [
      halo,
      across,
      TimedPath(
        points: [Point(c.x, c.y -. 18.0), Point(c.x, c.y +. 18.0)],
        thickness: 5.0,
        color: color,
        start: 0.0,
        end: 0.0,
        until: -1.0,
        fill: False,
      ),
    ]
    False -> [halo, across]
  }
}

fn ring_points(cx: Float, cy: Float, r: Float) -> List(Point) {
  let dirs = [
    #(1.0, 0.0),
    #(0.9239, 0.3827),
    #(0.7071, 0.7071),
    #(0.3827, 0.9239),
    #(0.0, 1.0),
    #(-0.3827, 0.9239),
    #(-0.7071, 0.7071),
    #(-0.9239, 0.3827),
    #(-1.0, 0.0),
    #(-0.9239, -0.3827),
    #(-0.7071, -0.7071),
    #(-0.3827, -0.9239),
    #(0.0, -1.0),
    #(0.3827, -0.9239),
    #(0.7071, -0.7071),
    #(0.9239, -0.3827),
    #(1.0, 0.0),
  ]
  list.map(dirs, fn(d) { Point(cx +. d.0 *. r, cy +. d.1 *. r) })
}
