//// Animator -- an application for program-generated drawings.

import builtins
import data
import drawing
import editor
import errors
import gleam/dynamic/decode
import gleam/float
import gleam/int
import gleam/list
import gleam/result
import heat
import life
import lustre
import lustre/attribute as attr
import lustre/effect.{type Effect}
import lustre/element.{type Element}
import lustre/element/html
import lustre/element/keyed
import lustre/event
import pade
import parser
import playground
import poly
import render
import shape.{type Path, type Point, Point}

/// Your app's public address, once you've deployed it in Problem 13, such as
/// "https://your-username.github.io/animator/".
pub const public_url = "https://5weiss.github.io/animator/"

/// Set to True if you would like your app's URL included in the course gallery.
pub const include_app_in_gallery = False

/// A link to your video from Problem 14, which anyone with the link can watch.
pub const video_url = ""

/// Set to True if you would like your video included in the course gallery.
pub const include_video_in_gallery = False

const blank_code = "fn draw(shape_slider: Int) -> List(Path) {\n  []\n}\n"

const path_color = "#ffffff"

/// Sentinel <option> value that opens the new-drawing prompt.
const new_drawing_value = "__new__"

/// A pointer press that moves less than this (in canvas units) is a click.
const click_size = 20.0

// ── Model ──────────────────────────────────────────────────────────────────────

/// What the canvas shows: the drawing from the code, or the scene playground.
pub type Mode {
  CodeMode
  SceneMode
  GravityMode
  HeatMode
  LifeMode
  PolyMode
  SlicesMode
  PadeMode
}

/// Polarity chosen for the magnetic brush: positive (+), negative (-), or
/// random (±) for each drawn curve.
pub type BrushPolarity {
  Positive
  Negative
  Random
}

/// A pointer press on the canvas: where it started, whether shift was held, and
/// the points it has passed through so far (newest first).
pub type Gesture {
  NoGesture
  Pressing(start: Point, shift: Bool, points: List(Point))
}

pub type Model {
  Model(
    // The code in the editor.
    source: String,
    // Whether the code editor is shown.
    code_open: Bool,
    // Parse/eval error to show, or "" when the drawing is fine.
    error: String,
    // Value passed to draw as shape_slider, in [0, 100].
    shape_slider: Int,
    // Animation speed multiple: 1.0 normal, 0 paused, negative reverse.
    speed: Float,
    // Name of the drawing currently open.
    current: String,
    // Saved drawings: #(name, source), starting from examples.all.
    drawings: List(#(String, String)),
    // Bumped when the select must remount (e.g. cancelled "new drawing").
    menu_epoch: Int,
    // Whether the canvas shows the code's drawing or the scene playground.
    mode: Mode,
    // The playground's bodies, charges, and dust.
    scene: playground.Scene,
    // Previous scenes so the user can undo added bodies/charges.
    scene_history: List(playground.Scene),
    // Whether past frames stay on the canvas (trails) or are replaced (clean).
    trails: Bool,
    // Polarity for newly drawn curves and clicked charges.
    polarity: BrushPolarity,
    // Joint stiffness (0 = unstuck, 100 = rigid).
    joint_strength: Int,
    // Horizontal wind in gravity mode (-100 = left, +100 = right).
    wind: Int,
    // Whether magnetic/gravity playback is paused (defaults to True).
    paused: Bool,
    // Interactive Game of Life board and undo stack.
    life_board: life.Board,
    life_history: List(life.Board),
    // Polynomial fitting & conformal analytic continuation state.
    poly_state: poly.PolyState,
    // Heat gun metal-melting state.
    heat_state: heat.HeatState,
    // A pointer press on the canvas, in scene/life/poly mode.
    gesture: Gesture,
  )
}

pub type Msg {
  SetCode(String)
  SetShapeSlider(Int)
  SetSpeed(Float)
  SelectDrawing(String)
  SetMode(Mode)
  // Pointer positions are in client (screen) pixels; update converts them.
  PointerDown(x: Float, y: Float, shift: Bool)
  PointerMove(x: Float, y: Float)
  PointerUp(x: Float, y: Float)
  PointerLeave
  HeatTick(Float)
  ResetHeat
  ToggleTrails
  TogglePause
  RandomizeCharges
  SetJointStrength(Int)
  SetWind(Int)
  SetPolarity(BrushPolarity)
  ContinueSim
  UndoScene
  ClearScene

  // Layout controls
  ToggleCode
}

// ── Canvas coordinates (playground_ffi.mjs) ───────────────────────────────────

@external(javascript, "./playground_ffi.mjs", "worldX")
fn world_x(client_x: Float) -> Float

@external(javascript, "./playground_ffi.mjs", "worldY")
fn world_y(client_y: Float) -> Float

fn to_world(x: Float, y: Float) -> Point {
  Point(world_x(x), world_y(y))
}

// ── Init ───────────────────────────────────────────────────────────────────────

pub fn init(_flags: Nil) -> #(Model, Effect(Msg)) {
  let drawings = data.load_library()
  let current = data.load_current(drawings)
  let source = case list.key_find(drawings, current) {
    Ok(src) -> src
    Error(Nil) -> blank_code
  }
  data.save_library(drawings)
  data.save_current(current)
  #(
    Model(
      source: source,
      code_open: True,
      error: "",
      shape_slider: 50,
      speed: 1.0,
      current: current,
      drawings: drawings,
      menu_epoch: 0,
      mode: CodeMode,
      scene: playground.empty_scene(),
      scene_history: [],
      trails: False,
      polarity: Positive,
      joint_strength: 100,
      wind: 0,
      paused: True,
      life_board: life.preset(50),
      life_history: [],
      poly_state: poly.default_state(50),
      heat_state: heat.empty(),
      gesture: NoGesture,
    ),
    // Effects that happen automatically at the start go here.
    effect.batch([
      editor.mount(source, SetCode),
      effect.from(fn(dispatch) { dispatch(SetCode(source)) }),
    ]),
  )
}

fn send_paths(_current: String, paths: List(Path)) -> Nil {
  paths
  |> list.map(fn(path) { render.render_path(path, path_color) })
  |> render.set_drawing
}

/// Replace the canvas drawing without restarting the clock (shape-slider drags).
fn set_paths(current: String) -> fn(List(Path)) -> Effect(Msg) {
  fn(paths) { effect.from(fn(_dispatch) { send_paths(current, paths) }) }
}

/// Push paths to the canvas and play the reveal from the start.
fn animate(current: String) -> fn(List(Path)) -> Effect(Msg) {
  fn(paths) {
    effect.from(fn(_dispatch) {
      send_paths(current, paths)
      render.reset_clock()
    })
  }
}

fn physics_kind(mode: Mode) -> playground.PhysicsKind {
  case mode {
    GravityMode -> playground.Gravity
    _ -> playground.Magnetic
  }
}

/// Show the playground's scene from its start.
fn show_scene(
  scene: playground.Scene,
  mode: Mode,
  trails: Bool,
  joint_strength: Int,
  wind: Int,
  paused: Bool,
  speed: Float,
) -> Effect(Msg) {
  let kind = physics_kind(mode)
  let eff_speed = case paused {
    True -> 0.0
    False -> speed
  }
  effect.from(fn(dispatch) {
    render.clear_on_frame()
    render.clear_trails()
    render.clear_preview()
    scene
    |> playground.to_render_paths(kind, trails, joint_strength, wind)
    |> render.set_timed_drawing
    render.reset_clock()
    render.set_speed(eff_speed)
    render.set_on_end(fn() { dispatch(ContinueSim) })
  })
}

/// Continue the playground's scene into the next batch, baking existing trails
/// onto the offscreen buffer so they don't reset at batch boundaries.
fn show_scene_continue(
  scene: playground.Scene,
  mode: Mode,
  trails: Bool,
  joint_strength: Int,
  wind: Int,
  paused: Bool,
  speed: Float,
) -> Effect(Msg) {
  let kind = physics_kind(mode)
  let eff_speed = case paused {
    True -> 0.0
    False -> speed
  }
  effect.from(fn(dispatch) {
    case trails {
      True -> render.bake_trails()
      False -> Nil
    }
    render.clear_preview()
    scene
    |> playground.to_render_paths(kind, trails, joint_strength, wind)
    |> render.set_timed_drawing
    render.reset_clock()
    render.set_speed(eff_speed)
    render.set_on_end(fn() { dispatch(ContinueSim) })
  })
}

fn show_heat(state: heat.HeatState) -> Effect(Msg) {
  effect.from(fn(_dispatch) {
    state
    |> heat.to_render_paths
    |> render.set_timed_drawing
    render.reset_clock()
  })
}

fn enter_heat(model: Model) -> #(Model, Effect(Msg)) {
  let paths = case run_source(model.shape_slider, model.source) {
    Ok(ps) -> ps
    Error(_) -> []
  }
  let state = heat.from_paths(paths)
  #(
    Model(..model, mode: HeatMode, heat_state: state, error: "", gesture: NoGesture),
    effect.from(fn(dispatch) {
      render.clear_on_end()
      render.clear_trails()
      render.clear_preview()
      state
      |> heat.to_render_paths
      |> render.set_timed_drawing
      render.reset_clock()
      render.set_speed(0.0)
      render.set_on_frame(fn(dt) { dispatch(HeatTick(dt)) })
    }),
  )
}

fn preview_color(polarity: BrushPolarity) -> String {
  case polarity {
    Positive -> "rgba(255, 180, 180, 0.45)"
    Negative -> "rgba(180, 210, 255, 0.45)"
    Random -> "rgba(255, 255, 255, 0.4)"
  }
}

fn show_preview(points: List(Point), polarity: BrushPolarity) -> Effect(Msg) {
  let color = preview_color(polarity)
  effect.from(fn(_dispatch) { render.set_preview(points, color) })
}

/// Show the Game of Life board from its start.
fn show_life(board: life.Board) -> Effect(Msg) {
  effect.from(fn(dispatch) {
    render.clear_preview()
    board
    |> life.to_render_paths
    |> render.set_timed_drawing
    render.reset_clock()
    render.set_on_end(fn() { dispatch(ContinueSim) })
  })
}

/// Show the polynomial fit in whichever poly-family mode is active.
fn show_poly(mode: Mode, state: poly.PolyState) -> Effect(Msg) {
  effect.from(fn(_dispatch) {
    let paths = case mode {
      SlicesMode -> poly.slice_paths(state)
      PadeMode -> pade.to_render_paths(state)
      _ -> poly.to_render_paths(state)
    }
    paths
    |> render.set_timed_drawing
    render.reset_clock()
  })
}

fn apply_speed(rate: Float) -> Effect(Msg) {
  effect.from(fn(_dispatch) { render.set_speed(rate) })
}

/// Range inputs emit whole numbers without a decimal ("-3", "1"), which
/// `float.parse` rejects — fall back to `int.parse` so endpoints still work.
fn parse_speed(raw: String, fallback: Float) -> Float {
  case float.parse(raw) {
    Ok(n) -> n
    Error(Nil) ->
      case int.parse(raw) {
        Ok(n) -> int.to_float(n)
        Error(Nil) -> fallback
      }
  }
}

// Parse and evaluate a draw function at the given shape-slider value, returning
// the rendered paths on success, or a human-readable message on failure.
fn run_source(shape_slider: Int, source: String) -> Result(List(Path), String) {
  case parser.parse_program(source, builtins.global_frame()) {
    Error(msg) -> Error(msg)
    Ok(program) ->
      drawing.try_draw(shape_slider, program)
      // Convert Error(EvalError) to Error(String) with a useful error message.
      |> result.map_error(errors.error_message)
  }
}

fn apply_source(
  model: Model,
  source: String,
  shape_slider: Int,
  on_ok: fn(List(Path)) -> Effect(Msg),
) -> #(Model, Effect(Msg)) {
  case run_source(shape_slider, source) {
    Ok(paths) -> #(
      Model(..model, error: "", source: source, shape_slider: shape_slider),
      on_ok(paths),
    )
    Error(msg) -> #(
      Model(..model, error: msg, source: source, shape_slider: shape_slider),
      effect.none(),
    )
  }
}

/// Persist the library and open `name` / `source` in the editor and canvas.
fn show_drawing(
  model: Model,
  drawings: List(#(String, String)),
  name: String,
  source: String,
) -> #(Model, Effect(Msg)) {
  data.save_library(drawings)
  data.save_current(name)
  let model =
    Model(..model, drawings: drawings, current: name, source: source)
  let #(model, run) =
    apply_source(model, source, model.shape_slider, animate(name))
  #(model, effect.batch([editor.mount(source, SetCode), run]))
}

fn open_drawing(model: Model, name: String) -> #(Model, Effect(Msg)) {
  let drawings = list.key_set(model.drawings, model.current, model.source)
  case list.key_find(drawings, name) {
    Error(Nil) -> #(model, effect.none())
    Ok(source) -> show_drawing(model, drawings, name, source)
  }
}

fn create_drawing(model: Model) -> #(Model, Effect(Msg)) {
  case data.prompt_drawing_name() {
    "" -> #(Model(..model, menu_epoch: model.menu_epoch + 1), effect.none())
    name -> {
      let drawings = list.key_set(model.drawings, model.current, model.source)
      case list.key_find(drawings, name) {
        Ok(_source) -> open_drawing(Model(..model, drawings: drawings), name)
        Error(Nil) ->
          show_drawing(
            model,
            list.append(drawings, [#(name, blank_code)]),
            name,
            blank_code,
          )
      }
    }
  }
}

// ── Scene playground ──────────────────────────────────────────────────────────

// A pointer press that ends: a drawn stroke becomes a body, and a click places
// a source (or a sink when shift was held).
fn finish_gesture(model: Model, end: Point) -> #(Model, Effect(Msg)) {
  case model.mode, model.gesture {
    _, NoGesture -> #(model, effect.none())
    CodeMode, _ | HeatMode, _ -> #(Model(..model, gesture: NoGesture), effect.none())
    LifeMode, Pressing(start, _shift, points) -> {
      let current = life.board_at(model.life_board, render.get_clock())
      let board = life.paint_points(current, [start, end, ..points])
      #(
        Model(
          ..model,
          life_board: board,
          life_history: [current, ..model.life_history],
          gesture: NoGesture,
        ),
        show_life(board),
      )
    }
    PolyMode, Pressing(start, _shift, points)
    | SlicesMode, Pressing(start, _shift, points)
    | PadeMode, Pressing(start, _shift, points) -> {
      let stroke = list.reverse([end, ..points])
      let stroke = case list.length(stroke) < 2 {
        True -> [start, end]
        False -> stroke
      }
      let next = poly.PolyState(..model.poly_state, stroke: stroke)
      #(
        Model(..model, poly_state: next, gesture: NoGesture),
        show_poly(model.mode, next),
      )
    }
    SceneMode, Pressing(start, shift, points)
    | GravityMode, Pressing(start, shift, points) -> {
      let kind = physics_kind(model.mode)
      let current =
        playground.scene_at(
          model.scene,
          render.get_clock(),
          kind,
          model.joint_strength,
          model.wind,
        )
      let stroke = list.reverse([end, ..points])
      let scene = case playground.stroke_size(stroke) >. click_size {
        True -> {
          let charge = case model.mode, model.polarity {
            GravityMode, _ -> 1.0
            _, Positive -> 1.0
            _, Negative -> -1.0
            _, Random ->
              case float.random() <. 0.5 {
                True -> -1.0
                False -> 1.0
              }
          }
          playground.add_stroke(current, stroke, charge, kind)
        }
        False -> {
          let is_neg = case model.mode, model.polarity {
            GravityMode, _ -> shift
            _, Negative -> !shift
            _, Positive | _, Random -> shift
          }
          let charge = playground.charge_at(start.x, start.y, is_neg)
          playground.Scene(
            ..current,
            charges: list.append(current.charges, [charge]),
          )
        }
      }
      #(
        Model(
          ..model,
          scene: scene,
          scene_history: [current, ..model.scene_history],
          gesture: NoGesture,
        ),
        show_scene(
          scene,
          model.mode,
          model.trails,
          model.joint_strength,
          model.wind,
          model.paused,
          model.speed,
        ),
      )
    }
  }
}

fn enter_physics(model: Model, target: Mode) -> #(Model, Effect(Msg)) {
  let kind = physics_kind(target)
  let scene = case model.mode {
    HeatMode -> {
      let paths = heat.to_paths(model.heat_state)
      playground.add_paths(playground.empty_scene(), paths, 1.0, kind)
    }
    _ ->
      case playground.is_empty(model.scene) {
        True ->
          case run_source(model.shape_slider, model.source) {
            Ok(paths) -> playground.add_paths(model.scene, paths, 1.0, kind)
            Error(_) -> model.scene
          }
        False ->
          case model.mode == target {
            True -> model.scene
            False -> playground.adapt_mode(model.scene, kind)
          }
      }
  }
  #(
    Model(..model, mode: target, scene: scene, error: "", gesture: NoGesture),
    show_scene(
      scene,
      target,
      model.trails,
      model.joint_strength,
      model.wind,
      model.paused,
      model.speed,
    ),
  )
}

// ── Update ─────────────────────────────────────────────────────────────────────

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    ToggleCode -> #(Model(..model, code_open: !model.code_open), effect.none())

    SetMode(SceneMode) -> enter_physics(model, SceneMode)

    SetMode(GravityMode) -> enter_physics(model, GravityMode)

    SetMode(HeatMode) -> enter_heat(model)

    SetMode(LifeMode) -> #(
      Model(..model, mode: LifeMode, error: "", gesture: NoGesture),
      show_life(model.life_board),
    )

    SetMode(PolyMode) -> #(
      Model(..model, mode: PolyMode, error: "", gesture: NoGesture),
      show_poly(PolyMode, model.poly_state),
    )

    SetMode(SlicesMode) -> #(
      Model(..model, mode: SlicesMode, error: "", gesture: NoGesture),
      show_poly(SlicesMode, model.poly_state),
    )

    SetMode(PadeMode) -> #(
      Model(..model, mode: PadeMode, error: "", gesture: NoGesture),
      show_poly(PadeMode, model.poly_state),
    )

    SetMode(CodeMode) -> {
      let #(next_model, fx) =
        apply_source(
          Model(
            ..model,
            mode: CodeMode,
            scene: playground.empty_scene(),
            scene_history: [],
            paused: True,
            gesture: NoGesture,
          ),
          model.source,
          model.shape_slider,
          animate(model.current),
        )
      #(next_model, effect.batch([apply_speed(model.speed), fx]))
    }

    // After each keystroke in the editor, evaluate user code and animate it.
    // In scene/life mode the canvas belongs to the playground, so only save text.
    SetCode(text) -> {
      let drawings = list.key_set(model.drawings, model.current, text)
      data.save_library(drawings)
      case model.mode {
        CodeMode ->
          apply_source(
            Model(..model, drawings: drawings),
            text,
            model.shape_slider,
            animate(model.current),
          )
        SceneMode
        | GravityMode
        | HeatMode
        | LifeMode
        | PolyMode
        | SlicesMode
        | PadeMode -> #(
          Model(..model, drawings: drawings, source: text),
          effect.none(),
        )
      }
    }

    // Shape slider: redraw at the new value, keeping the current clock so a
    // finished drawing updates in place instead of restarting.
    SetShapeSlider(n) ->
      case model.mode {
        CodeMode -> apply_source(model, model.source, n, set_paths(model.current))
        SceneMode | GravityMode -> {
          // Re-import the code drawing at the new shape_slider value while
          // keeping placed charges/wells.
          let kind = physics_kind(model.mode)
          let base =
            playground.Scene(..playground.empty_scene(), charges: model.scene.charges)
          let scene = case run_source(n, model.source) {
            Ok(paths) -> playground.add_paths(base, paths, 1.0, kind)
            Error(_) -> model.scene
          }
          #(
            Model(..model, shape_slider: n, scene: scene),
            show_scene(
              scene,
              model.mode,
              model.trails,
              model.joint_strength,
              model.wind,
              model.paused,
              model.speed,
            ),
          )
        }
        LifeMode -> {
          let board = life.preset(n)
          #(
            Model(
              ..model,
              shape_slider: n,
              life_board: board,
              life_history: [model.life_board, ..model.life_history],
            ),
            show_life(board),
          )
        }
        PolyMode | SlicesMode | PadeMode -> {
          let next =
            poly.PolyState(
              ..model.poly_state,
              degree: poly.degree_from_slider(n),
            )
          #(
            Model(..model, shape_slider: n, poly_state: next),
            show_poly(model.mode, next),
          )
        }
        HeatMode -> {
          let paths = case run_source(n, model.source) {
            Ok(ps) -> ps
            Error(_) -> []
          }
          let next = heat.from_paths(paths)
          #(Model(..model, shape_slider: n, heat_state: next), show_heat(next))
        }
      }

    SetSpeed(rate) -> {
      let fx = case model.mode, model.paused {
        SceneMode, True | GravityMode, True -> effect.none()
        _, _ -> apply_speed(rate)
      }
      #(Model(..model, speed: rate), fx)
    }

    SelectDrawing(choice) ->
      case choice == new_drawing_value {
        True -> create_drawing(model)
        False -> open_drawing(model, choice)
      }

    PointerDown(x, y, shift) ->
      case model.mode {
        SceneMode | GravityMode | LifeMode | PolyMode | SlicesMode | PadeMode -> #(
          Model(
            ..model,
            gesture: Pressing(to_world(x, y), shift, []),
          ),
          effect.none(),
        )
        HeatMode -> {
          let pt = to_world(x, y)
          let next =
            model.heat_state
            |> heat.set_cursor(pt.x, pt.y)
            |> heat.set_boost(True)
          #(Model(..model, heat_state: next), effect.none())
        }
        CodeMode -> #(model, effect.none())
      }

    PointerMove(x, y) ->
      case model.mode {
        HeatMode -> {
          let pt = to_world(x, y)
          let next = heat.set_cursor(model.heat_state, pt.x, pt.y)
          #(Model(..model, heat_state: next), effect.none())
        }
        _ ->
          case model.gesture {
            Pressing(start, shift, points) -> {
              let pt = to_world(x, y)
              let next_points = [pt, ..points]
              let fx = case model.mode {
                SceneMode ->
                  show_preview(list.reverse([pt, ..points]), model.polarity)
                GravityMode ->
                  effect.from(fn(_d) {
                    render.set_preview(
                      list.reverse([pt, ..points]),
                      "rgba(255, 230, 168, 0.45)",
                    )
                  })
                _ -> effect.none()
              }
              #(
                Model(..model, gesture: Pressing(start, shift, next_points)),
                fx,
              )
            }
            NoGesture -> #(model, effect.none())
          }
      }

    PointerUp(x, y) ->
      case model.mode {
        HeatMode -> {
          let next = heat.set_boost(model.heat_state, False)
          #(Model(..model, heat_state: next), effect.none())
        }
        _ -> finish_gesture(model, to_world(x, y))
      }

    PointerLeave ->
      case model.mode {
        HeatMode -> {
          let next = heat.clear_cursor(model.heat_state)
          #(Model(..model, heat_state: next), show_heat(next))
        }
        _ -> #(model, effect.none())
      }

    HeatTick(dt) ->
      case model.mode {
        HeatMode -> {
          let next = heat.step(model.heat_state, dt)
          #(Model(..model, heat_state: next), show_heat(next))
        }
        _ -> #(model, effect.none())
      }

    ResetHeat ->
      case model.mode {
        HeatMode -> enter_heat(model)
        _ -> #(model, effect.none())
      }

    ToggleTrails -> {
      let trails = !model.trails
      #(
        Model(..model, trails: trails),
        show_scene(
          model.scene,
          model.mode,
          trails,
          model.joint_strength,
          model.wind,
          model.paused,
          model.speed,
        ),
      )
    }

    TogglePause -> {
      let paused = !model.paused
      let eff_speed = case paused {
        True -> 0.0
        False -> model.speed
      }
      #(Model(..model, paused: paused), apply_speed(eff_speed))
    }

    RandomizeCharges ->
      case model.mode {
        SceneMode -> {
          let current =
            playground.scene_at(
              model.scene,
              render.get_clock(),
              playground.Magnetic,
              model.joint_strength,
              model.wind,
            )
          let scene = playground.randomize_charges(current)
          #(
            Model(
              ..model,
              scene: scene,
              scene_history: [current, ..model.scene_history],
            ),
            show_scene(
              scene,
              model.mode,
              model.trails,
              model.joint_strength,
              model.wind,
              model.paused,
              model.speed,
            ),
          )
        }
        _ -> #(model, effect.none())
      }

    SetJointStrength(s) -> {
      let kind = physics_kind(model.mode)
      let current =
        playground.scene_at(
          model.scene,
          render.get_clock(),
          kind,
          model.joint_strength,
          model.wind,
        )
      #(
        Model(..model, joint_strength: s, scene: current),
        show_scene(
          current,
          model.mode,
          model.trails,
          s,
          model.wind,
          model.paused,
          model.speed,
        ),
      )
    }

    SetWind(w) -> {
      let kind = physics_kind(model.mode)
      let current =
        playground.scene_at(
          model.scene,
          render.get_clock(),
          kind,
          model.joint_strength,
          model.wind,
        )
      #(
        Model(..model, wind: w, scene: current),
        show_scene(
          current,
          model.mode,
          model.trails,
          model.joint_strength,
          w,
          model.paused,
          model.speed,
        ),
      )
    }

    SetPolarity(p) -> #(Model(..model, polarity: p), effect.none())

    ContinueSim ->
      case model.mode {
        SceneMode | GravityMode -> {
          let kind = physics_kind(model.mode)
          let next =
            playground.advance_batch(
              model.scene,
              kind,
              model.joint_strength,
              model.wind,
            )
          #(
            Model(..model, scene: next),
            show_scene_continue(
              next,
              model.mode,
              model.trails,
              model.joint_strength,
              model.wind,
              model.paused,
              model.speed,
            ),
          )
        }
        LifeMode -> {
          let next = life.advance_batch(model.life_board)
          #(Model(..model, life_board: next), show_life(next))
        }
        _ -> #(model, effect.none())
      }

    UndoScene ->
      case model.mode {
        SceneMode | GravityMode ->
          case model.scene_history {
            [] -> #(model, effect.none())
            [prev, ..rest] -> #(
              Model(..model, scene: prev, scene_history: rest, gesture: NoGesture),
              show_scene(
                prev,
                model.mode,
                model.trails,
                model.joint_strength,
                model.wind,
                model.paused,
                model.speed,
              ),
            )
          }
        LifeMode ->
          case model.life_history {
            [] -> #(model, effect.none())
            [prev, ..rest] -> #(
              Model(
                ..model,
                life_board: prev,
                life_history: rest,
                gesture: NoGesture,
              ),
              show_life(prev),
            )
          }
        CodeMode | HeatMode | PolyMode | SlicesMode | PadeMode -> #(
          model,
          effect.none(),
        )
      }

    ClearScene ->
      case model.mode {
        SceneMode | GravityMode -> {
          let scene = playground.empty_scene()
          #(
            Model(
              ..model,
              scene: scene,
              scene_history: [model.scene, ..model.scene_history],
            ),
            show_scene(
              scene,
              model.mode,
              model.trails,
              model.joint_strength,
              model.wind,
              model.paused,
              model.speed,
            ),
          )
        }
        LifeMode -> {
          let board = life.empty()
          #(
            Model(
              ..model,
              life_board: board,
              life_history: [model.life_board, ..model.life_history],
            ),
            show_life(board),
          )
        }
        PolyMode | SlicesMode | PadeMode -> {
          let next = poly.default_state(model.shape_slider)
          #(Model(..model, poly_state: next), show_poly(model.mode, next))
        }
        CodeMode | HeatMode -> #(model, effect.none())
      }
  }
}

// ── View ──────────────────────────────────────────────────────────────────
//
// Two side-by-side panes: the code editor on the left and its rendered output on
// the right. The code column can be hidden to expand the right pane.

pub fn view(model: Model) -> Element(Msg) {
  let app_class = case model.code_open {
    True -> "app"
    False -> "app code-hidden"
  }
  // The code column still exists even when hidden (CSS collapses it) so the
  // mounted CodeMirror editor keeps its state across show/hide.
  html.div([attr.class(app_class)], [
    html.div([attr.class("code-col")], [
      editor.view_panel(ToggleCode, view_drawing_select(model)),
    ]),
    view_anim(model),
  ])
}

fn view_drawing_select(model: Model) -> Element(Msg) {
  let options =
    list.map(model.drawings, fn(pair) {
      let #(name, _) = pair
      html.option(
        [attr.value(name), attr.selected(name == model.current)],
        name,
      )
    })
  let options =
    list.append(options, [
      html.option([attr.value(new_drawing_value)], "+ new drawing"),
    ])
  // Remount when the menu epoch changes so a cancelled "new" resets the UI.
  keyed.fragment([
    #(
      model.current <> ":" <> int.to_string(model.menu_epoch),
      html.select(
        [
          attr.class("drawing-select"),
          attr.value(model.current),
          attr.attribute("data-test-id", "drawing-select"),
          event.on_change(SelectDrawing),
        ],
        options,
      ),
    ),
  ])
}

fn view_anim(model: Model) -> Element(Msg) {
  html.div([attr.class("canvas-area")], [
    view_reveal_code(model),
    view_mode_toggle(model),
    view_scene_pause(model),
    view_scene_trails(model),
    view_scene_undo(model),
    view_scene_clear(model),
    view_scene_polarity(model),
    view_scene_rand(model),
    html.canvas([
      attr.id("animation-canvas"),
      attr.class(canvas_class(model)),
      event.on("pointerdown", pointer_down_decoder()),
      event.on("pointermove", pointer_decoder(PointerMove)),
      event.on("pointerup", pointer_decoder(PointerUp)),
      event.on("pointerleave", decode.success(PointerLeave)),
    ]),
    view_controls(model),
    view_error(model),
  ])
}

fn canvas_class(model: Model) -> String {
  case model.mode {
    CodeMode -> "canvas"
    SceneMode
    | GravityMode
    | HeatMode
    | LifeMode
    | PolyMode
    | SlicesMode
    | PadeMode -> "canvas scene"
  }
}

// A pointer event's client position, passed to build as x and y.
fn pointer_decoder(build: fn(Float, Float) -> Msg) -> decode.Decoder(Msg) {
  use x <- decode.field("clientX", decode.float)
  use y <- decode.field("clientY", decode.float)
  decode.success(build(x, y))
}

fn pointer_down_decoder() -> decode.Decoder(Msg) {
  use x <- decode.field("clientX", decode.float)
  use y <- decode.field("clientY", decode.float)
  use shift <- decode.field("shiftKey", decode.bool)
  decode.success(PointerDown(x, y, shift))
}

fn view_mode_toggle(model: Model) -> Element(Msg) {
  let btn = fn(m, label, title) {
    let cls = case model.mode == m {
      True -> "icon-btn active"
      False -> "icon-btn"
    }
    html.button(
      [
        attr.class(cls),
        attr.attribute("title", title),
        event.on_click(SetMode(m)),
      ],
      [html.text(label)],
    )
  }
  html.div([attr.class("mode-toggle")], [
    btn(CodeMode, "code", "Show the drawing code"),
    btn(SceneMode, "magnetic", "Show the magnetic playground"),
    btn(GravityMode, "gravity", "Show the gravity playground"),
    btn(HeatMode, "heat gun", "Melt the metal drawing with your cursor"),
  ])
}

fn view_scene_pause(model: Model) -> Element(Msg) {
  case model.mode {
    HeatMode ->
      html.button(
        [
          attr.class("icon-btn scene-pause"),
          attr.attribute("title", "Reset metal drawing"),
          event.on_click(ResetHeat),
        ],
        [html.text("reset")],
      )
    SceneMode | GravityMode -> {
      let #(label, title) = case model.paused {
        True -> #("play", "Start simulation")
        False -> #("pause", "Pause simulation")
      }
      html.button(
        [
          attr.class("icon-btn scene-pause"),
          attr.attribute("title", title),
          event.on_click(TogglePause),
        ],
        [html.text(label)],
      )
    }
    _ -> element.none()
  }
}

fn view_scene_trails(model: Model) -> Element(Msg) {
  case model.mode {
    CodeMode | HeatMode | LifeMode | PolyMode | SlicesMode | PadeMode -> element.none()
    SceneMode | GravityMode -> {
      let #(label, title) = case model.trails {
        True -> #("trails", "Switch to clean frames (no trails)")
        False -> #("clean", "Switch to trails mode (keep past frames)")
      }
      html.button(
        [
          attr.class("icon-btn scene-trails"),
          attr.attribute("title", title),
          event.on_click(ToggleTrails),
        ],
        [html.text(label)],
      )
    }
  }
}

fn view_scene_undo(model: Model) -> Element(Msg) {
  case model.mode {
    CodeMode | HeatMode | PolyMode | SlicesMode | PadeMode -> element.none()
    SceneMode | GravityMode ->
      html.button(
        [
          attr.class("icon-btn scene-undo"),
          attr.attribute("title", "Delete the last added body or charge"),
          attr.disabled(model.scene_history == []),
          event.on_click(UndoScene),
        ],
        [html.text("undo")],
      )
    LifeMode ->
      html.button(
        [
          attr.class("icon-btn scene-trails"),
          attr.attribute("title", "Undo last edit"),
          attr.disabled(model.life_history == []),
          event.on_click(UndoScene),
        ],
        [html.text("undo")],
      )
  }
}

fn view_scene_clear(model: Model) -> Element(Msg) {
  case model.mode {
    CodeMode | HeatMode -> element.none()
    SceneMode | GravityMode ->
      html.button(
        [
          attr.class("icon-btn scene-clear"),
          attr.attribute("title", "Remove all bodies and charges"),
          event.on_click(ClearScene),
        ],
        [html.text("clear")],
      )
    LifeMode ->
      html.button(
        [
          attr.class("icon-btn scene-undo"),
          attr.attribute("title", "Clear the board"),
          event.on_click(ClearScene),
        ],
        [html.text("clear")],
      )
    PolyMode | SlicesMode | PadeMode ->
      html.button(
        [
          attr.class("icon-btn scene-trails"),
          attr.attribute("title", "Reset to sample curve"),
          event.on_click(ClearScene),
        ],
        [html.text("reset")],
      )
  }
}

fn view_scene_polarity(model: Model) -> Element(Msg) {
  case model.mode {
    CodeMode | GravityMode | HeatMode | LifeMode | PolyMode | SlicesMode | PadeMode ->
      element.none()
    SceneMode -> {
      let btn = fn(p, label, title) {
        let cls = case model.polarity == p {
          True -> "icon-btn active"
          False -> "icon-btn"
        }
        html.button(
          [
            attr.class(cls),
            attr.attribute("title", title),
            event.on_click(SetPolarity(p)),
          ],
          [html.text(label)],
        )
      }
      html.div([attr.class("scene-polarity")], [
        btn(Positive, "+", "Positive polarity (+)"),
        btn(Negative, "−", "Negative polarity (−)"),
        btn(Random, "±", "Random polarity (±)"),
      ])
    }
  }
}

fn view_scene_rand(model: Model) -> Element(Msg) {
  case model.mode {
    SceneMode ->
      html.button(
        [
          attr.class("icon-btn scene-rand"),
          attr.attribute("title", "Randomize +/- polarity of every segment"),
          event.on_click(RandomizeCharges),
        ],
        [html.text("rand ±")],
      )
    _ -> element.none()
  }
}

fn view_controls(model: Model) -> Element(Msg) {
  html.div([attr.class("controls")], [
    html.label([attr.class("control")], [
      html.span([attr.class("control-label")], [html.text("shape")]),
      html.input([
        attr.type_("range"),
        attr.min("0"),
        attr.max("100"),
        attr.value(int.to_string(model.shape_slider)),
        attr.attribute("data-test-id", "shape-slider"),
        event.on_input(fn(v) {
          SetShapeSlider(result.unwrap(int.parse(v), model.shape_slider))
        }),
      ]),
    ]),
    html.label([attr.class("control")], [
      html.span([attr.class("control-label")], [html.text("speed")]),
      // Zero sits at mid-track (-3…3); left of the tick is reverse.
      html.div([attr.class("speed-track")], [
        html.span(
          [
            attr.class("speed-zero"),
            attr.attribute("aria-hidden", "true"),
            attr.attribute("title", "0 — pause / reverse ←"),
          ],
          [],
        ),
        html.input([
          attr.type_("range"),
          attr.min("-3"),
          attr.max("3"),
          attr.step("0.1"),
          attr.value(float.to_string(model.speed)),
          attr.attribute("data-test-id", "speed-slider"),
          event.on_input(fn(v) {
            SetSpeed(parse_speed(v, model.speed))
          }),
        ]),
      ]),
    ]),
    view_joints_slider(model),
    view_wind_slider(model),
  ])
}

fn view_joints_slider(model: Model) -> Element(Msg) {
  case model.mode {
    SceneMode | GravityMode ->
      html.label([attr.class("control")], [
        html.span([attr.class("control-label")], [html.text("joints")]),
        html.input([
          attr.type_("range"),
          attr.min("0"),
          attr.max("100"),
          attr.value(int.to_string(model.joint_strength)),
          event.on_input(fn(v) {
            SetJointStrength(result.unwrap(int.parse(v), model.joint_strength))
          }),
        ]),
      ])
    _ -> element.none()
  }
}

fn view_wind_slider(model: Model) -> Element(Msg) {
  case model.mode {
    GravityMode ->
      html.label([attr.class("control")], [
        html.span([attr.class("control-label")], [html.text("wind")]),
        html.input([
          attr.type_("range"),
          attr.min("-100"),
          attr.max("100"),
          attr.value(int.to_string(model.wind)),
          event.on_input(fn(v) {
            SetWind(result.unwrap(int.parse(v), model.wind))
          }),
        ]),
      ])
    _ -> element.none()
  }
}

fn view_error(model: Model) -> Element(Msg) {
  case model.error {
    "" -> element.none()
    msg -> html.pre([attr.class("output")], [html.text(msg)])
  }
}

// The button that brings the code column back, overlaid on the top-left of the
// right pane. Nothing is rendered while the column is already showing (its own
// header holds the button that hides it).
fn view_reveal_code(model: Model) -> Element(Msg) {
  case model.code_open {
    True -> element.none()
    False ->
      html.button(
        [
          attr.class("icon-btn reveal-code"),
          attr.attribute("title", "Show code"),
          event.on_click(ToggleCode),
        ],
        [html.text("⟩")],
      )
  }
}

// ── Main ───────────────────────────────────────────────────────────────────────

pub fn main() -> Nil {
  let app = lustre.application(init, update, view)
  let assert Ok(_) = lustre.start(app, "#app", Nil)
  Nil
}
