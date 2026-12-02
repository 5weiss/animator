//// The library of saved drawings. A drawing is a name and the source of its draw
//// function.

import examples
import gleam/dynamic/decode
import gleam/json
import gleam/list

// ── localStorage (data_ffi.mjs) ───────────────────────────────────────────────

/// The string stored in localStorage under key, or an Error if there isn't one.
@external(javascript, "./data_ffi.mjs", "storageGet")
pub fn storage_get(key: String) -> Result(String, Nil)

/// Store value in localStorage under key, replacing anything already there. If that
/// isn't possible, this logs the reason to the browser console.
@external(javascript, "./data_ffi.mjs", "storageSet")
pub fn storage_set(key: String, value: String) -> Nil

// ── The new-drawing prompt (data_ffi.mjs) ─────────────────────────────────────

/// Prompt the user to name a new drawing; "" (empty string) means they
/// cancelled or left it blank.
@external(javascript, "./data_ffi.mjs", "promptDrawingName")
pub fn prompt_drawing_name() -> String

// ── Persisted library ─────────────────────────────────────────────────────────

const drawings_key = "animator-drawings"

const current_key = "animator-current"

/// Drawings from localStorage, or `examples.all` when nothing valid is saved.
/// Examples added to the app after a browser saved its library are appended, so
/// returning visitors still get them.
pub fn load_library() -> List(#(String, String)) {
  case storage_get(drawings_key) {
    Error(Nil) -> examples.all
    Ok(raw) ->
      case json.parse(raw, using: decode.list(drawing_decoder())) {
        Ok([]) -> examples.all
        Ok(drawings) ->
          drawings
          |> list.filter(fn(pair) { pair.0 != "game_of_life" })
          |> fn(d) { list.append(d, missing_examples(d)) }
        Error(_) -> examples.all
      }
  }
}

// The examples whose names aren't in drawings.
fn missing_examples(drawings: List(#(String, String))) -> List(#(String, String)) {
  list.filter(examples.all, fn(pair) {
    let #(name, _) = pair
    case list.key_find(drawings, name) {
      Ok(_) -> False
      Error(Nil) -> True
    }
  })
}

/// Write the full drawing library to localStorage.
pub fn save_library(drawings: List(#(String, String))) -> Nil {
  drawings
  |> list.map(fn(pair) {
    let #(name, source) = pair
    json.object([
      #("name", json.string(name)),
      #("source", json.string(source)),
    ])
  })
  |> json.preprocessed_array
  |> json.to_string
  |> fn(raw) { storage_set(drawings_key, raw) }
}

/// The previously selected drawing name, if it still exists in `drawings`.
pub fn load_current(drawings: List(#(String, String))) -> String {
  let fallback = case drawings {
    [#(name, _), ..] -> name
    [] -> "drawing"
  }
  case storage_get(current_key) {
    Error(Nil) -> fallback
    Ok(name) ->
      case list.key_find(drawings, name) {
        Ok(_) -> name
        Error(Nil) -> fallback
      }
  }
}

/// Remember which drawing is open.
pub fn save_current(name: String) -> Nil {
  storage_set(current_key, name)
}

fn drawing_decoder() -> decode.Decoder(#(String, String)) {
  use name <- decode.field("name", decode.string)
  use source <- decode.field("source", decode.string)
  decode.success(#(name, source))
}
