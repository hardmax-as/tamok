// The still image remains visible until the first successful WebGL frame.
import fragment from "./assets/fjellglass.frag?raw";

const hero = document.querySelector<HTMLElement>(".hero")!;
const canvas = hero.querySelector("canvas")!;
const motion = document.querySelector<HTMLButtonElement>("#motion")!;
const sceneRadios = Array.from(
  document.querySelectorAll<HTMLInputElement>('input[name="scene"]'),
);
const sceneButtons = Array.from(
  document.querySelectorAll<HTMLButtonElement>("[data-scene-toggle]"),
);
const reduced = matchMedia("(prefers-reduced-motion: reduce)");

let enabled = !reduced.matches;
let visible = false;
let frame = 0;
let previous = -Infinity;
let seconds = 40;
let lastTick = 0;
let point = [0.5, 0.66];
let panX = 0.5;
let panY = 0.66;
let hoverTarget = 0;
let hoverLevel = 0;
let draw: ((time: number) => void) | undefined;
let glLost = false;

function activeScene(): "night" | "dawn" {
  const checked = sceneRadios.find((input) => input.checked);
  return checked?.value === "dawn" ? "dawn" : "night";
}

function setScene(scene: "night" | "dawn") {
  document.documentElement.dataset.scene = scene;
  for (const radio of sceneRadios) {
    radio.checked = radio.value === scene;
  }
  for (const button of sceneButtons) {
    const isTarget = button.dataset.sceneToggle === scene;
    button.setAttribute("aria-pressed", String(isTarget));
  }
}

function makeRenderer() {
  const gl = canvas.getContext("webgl", {
    alpha: false,
    antialias: false,
    powerPreference: "low-power",
  });
  if (!gl) return;
  const program = gl.createProgram()!;
  for (const [kind, source] of [
    [
      gl.VERTEX_SHADER,
      "attribute vec2 pos; void main(){gl_Position=vec4(pos,0.,1.);}",
    ],
    [gl.FRAGMENT_SHADER, fragment],
  ] as const) {
    const shader = gl.createShader(kind)!;
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) return;
    gl.attachShader(program, shader);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) return;
  gl.useProgram(program);
  const position = gl.getAttribLocation(program, "pos");
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.bufferData(
    gl.ARRAY_BUFFER,
    new Float32Array([-1, -1, 3, -1, -1, 3]),
    gl.STATIC_DRAW,
  );
  gl.enableVertexAttribArray(position);
  gl.vertexAttribPointer(position, 2, gl.FLOAT, false, 0, 0);
  const uniform = (key: string) => gl.getUniformLocation(program, key);
  const size = uniform("res"),
    time = uniform("t"),
    night = uniform("night"),
    pointer = uniform("pointer"),
    hover = uniform("hover");
  return (t: number) => {
    const width = Math.max(1, Math.round(canvas.clientWidth * 0.6));
    const height = Math.max(1, Math.round(canvas.clientHeight * 0.6));
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    gl.viewport(0, 0, width, height);
    gl.uniform2f(size, width, height);
    gl.uniform1f(time, t);
    gl.uniform1f(night, activeScene() === "night" ? 1 : 0);
    panX += (point[0] - panX) * 0.1;
    panY += (point[1] - panY) * 0.1;
    hoverLevel += (hoverTarget - hoverLevel) * 0.08;
    gl.uniform2f(pointer, panX, panY);
    gl.uniform1f(hover, hoverLevel);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  };
}

function sync() {
  cancelAnimationFrame(frame);
  const animate = enabled && visible && !document.hidden;
  canvas.hidden = !animate;
  motion.setAttribute("aria-pressed", String(enabled));
  if (!animate) return;
  if (!glLost) draw ??= makeRenderer();
  if (glLost || !draw) {
    // No WebGL: keep the still backdrop. Motion still controls the app preview.
    canvas.hidden = true;
    return;
  }
  lastTick = performance.now();
  previous = -Infinity;
  function tick(now: number) {
    if (now - previous >= 1000 / 20) {
      seconds += Math.min(now - lastTick, 100) / 1000;
      lastTick = previous = now;
      draw!(seconds);
    }
    frame = requestAnimationFrame(tick);
  }
  tick(lastTick);
}

canvas.hidden = true;
motion.hidden = false;

for (const radio of sceneRadios) {
  radio.addEventListener("change", () => setScene(activeScene()));
}
for (const button of sceneButtons) {
  button.addEventListener("click", () => {
    const target = button.dataset.sceneToggle === "dawn" ? "dawn" : "night";
    setScene(target);
  });
}

hero.addEventListener("pointermove", (e) => {
  const r = hero.getBoundingClientRect();
  point = [
    Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)),
    Math.min(1, Math.max(0, 1 - (e.clientY - r.top) / r.height)),
  ];
  hoverTarget = 1;
});
hero.addEventListener("pointerleave", () => {
  point = [0.5, 0.66];
  hoverTarget = 0;
});
motion.onclick = () => {
  enabled = !enabled;
  sync();
};
reduced.addEventListener("change", () => {
  enabled = !reduced.matches;
  sync();
});
document.addEventListener("visibilitychange", sync);
canvas.addEventListener("webglcontextlost", () => {
  glLost = true;
  sync();
});

new IntersectionObserver(([entry]) => {
  visible = entry.isIntersecting;
  sync();
}).observe(hero);

setScene(activeScene());
sync();
