// Turns pointer positions on the canvas into its world, which runs from -500 to
// 500 on each axis (the same mapping canvas.mjs draws with).

function canvasRect() {
  return document.getElementById("animation-canvas").getBoundingClientRect();
}

export function worldX(clientX) {
  const r = canvasRect();
  return ((clientX - r.left) / r.width) * 1000 - 500;
}

export function worldY(clientY) {
  const r = canvasRect();
  return ((clientY - r.top) / r.height) * 1000 - 500;
}
