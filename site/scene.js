// The hand and the face: drawing, following the pointer, and deciding when to speak up.
//
// The deciding part is a straight port of the app's own detector, with the pointer standing in
// for the webcam: ProximityAnalyzer.swift, GestureDetector.swift and DetectorConfig.swift.

export const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
export const lerp = (a, b, t) => a + (b - a) * t;
const ease = (t) => t * t * (3 - 2 * t);

/* ---------- Detector (ported from Shoo/Detection) ---------- */

/** DetectorConfig.from(sensitivity:) */
export function configFor(sensitivity) {
  const s = clamp(sensitivity, 0, 1);
  return {
    reach: lerp(0.02, 0.08, s),
    enter: lerp(0.85, 0.6, s),
    exit: lerp(0.55, 0.35, s),
    pad: lerp(0, 0.03, s),
    frames: s > 0.66 ? 3 : s > 0.33 ? 4 : s > 0.15 ? 5 : 6,
    chinRestPenalty: 0.4,
    smoothing: 0.5,
  };
}

const distanceToBox = (p, b) =>
  Math.hypot(Math.max(b.x - p.x, 0, p.x - b.x - b.w), Math.max(b.y - p.y, 0, p.y - b.y - b.h));
const inside = (p, b) => p.x >= b.x && p.x <= b.x + b.w && p.y >= b.y && p.y <= b.y + b.h;
const inflate = (b, d) => ({ x: b.x - d, y: b.y - d, w: b.w + 2 * d, h: b.h + 2 * d });

/** AlertManager.requiredSustainedHits in the app. */
export const HITS = 3;

/** Coordinates are normalised to the camera frame, 0 to 1 on both axes, y down. */
export class Detector {
  constructor(sensitivity = 0.5) {
    this.config = configFor(sensitivity);
    this.reset();
  }

  reset() {
    this.mouth = this.nose = 0;
    this.sustainedMouth = this.sustainedNose = 0;
    this.active = null;
    this.hits = 0;
  }

  /** The app reminds you only once the detector has said so for this many frames. */
  get due() {
    return this.hits >= HITS;
  }

  regions(face) {
    return {
      mouth: inflate(face.mouth, this.config.pad),
      nose: inflate(face.nose, this.config.pad),
      chin: face.chin,
    };
  }

  score(box, points) {
    let total = 0;
    for (const p of points) {
      total += clamp(1 - distanceToBox(p, box) / this.config.reach, 0, 1) * p.weight * p.confidence;
    }
    return clamp(total, 0, 1);
  }

  /** One frame in, one verdict out: null, "mouth" or "nose". */
  ingest(face, points) {
    const c = this.config;
    const r = this.regions(face);
    let mouth = this.score(r.mouth, points);
    const nose = this.score(r.nose, points);
    const chinRest =
      !points.some((p) => inside(p, r.mouth)) && points.some((p) => inside(p, r.chin));
    if (mouth > 0 && chinRest) mouth *= c.chinRestPenalty;

    this.mouth = c.smoothing * mouth + (1 - c.smoothing) * this.mouth;
    this.nose = c.smoothing * nose + (1 - c.smoothing) * this.nose;
    this.sustainedMouth = this.mouth >= c.enter ? this.sustainedMouth + 1 : 0;
    this.sustainedNose = this.nose >= c.enter ? this.sustainedNose + 1 : 0;
    const mouthOk = this.sustainedMouth >= c.frames;
    const noseOk = this.sustainedNose >= c.frames;

    if (!this.active) {
      if (mouthOk && noseOk) this.active = this.mouth >= this.nose ? "mouth" : "nose";
      else if (mouthOk) this.active = "mouth";
      else if (noseOk) this.active = "nose";
    } else if (this.active === "mouth") {
      if (this.mouth <= c.exit) this.active = noseOk ? "nose" : null;
      else if (noseOk && this.nose > this.mouth) this.active = "nose";
    } else {
      if (this.nose <= c.exit) this.active = mouthOk ? "mouth" : null;
      else if (mouthOk && this.mouth > this.nose) this.active = "mouth";
    }
    this.hits = this.active ? this.hits + 1 : 0;
    return this.active;
  }
}

/* ---------- Hand ---------- */

// Fingers in the hand's own space: x runs from the wrist towards the fingertips, y across the
// palm, thumb side negative. Same build as the app icon: a palm and five capsules.
const FINGERS = [
  { x: 92, y: -39, len: 92, open: -11, shut: 5, w: 30 }, // index
  { x: 100, y: -13, len: 106, open: -3, shut: 1, w: 31 }, // middle
  { x: 97, y: 14, len: 98, open: 5, shut: -5, w: 30 }, // ring
  { x: 86, y: 38, len: 74, open: 14, shut: -9, w: 27 }, // little
];
const THUMB = { x: 34, y: -34, len: 88, open: -52, shut: -14, w: 34 };
const RAD = Math.PI / 180;

/**
 * The 21 joints of a hand, the same set Vision reports: wrist, then four per finger.
 * `pinch` runs from 0 (open hand) to 1 (fingertips gathered, ready to be bitten).
 */
export function handJoints({ x, y, angle, scale, pinch = 0, drum = 0 }) {
  const cos = Math.cos(angle);
  const sin = Math.sin(angle);
  const place = (px, py) => ({
    x: x + (px * cos - py * sin) * scale,
    y: y + (px * sin + py * cos) * scale,
  });
  const chain = (f, i) => {
    const thumb = f === THUMB;
    const tap = thumb ? 0 : Math.max(0, Math.sin(drum - i * 0.9)) * 0.16 * (drum ? 1 : 0);
    const a = lerp(f.open, f.shut, pinch) * RAD;
    const bend = lerp(thumb ? 14 : 0, thumb ? 34 : 0, pinch) * RAD;
    const len = f.len * lerp(1, thumb ? 0.92 : 0.8, pinch) * (1 - tap);
    const out = [place(f.x, f.y)];
    let px = f.x;
    let py = f.y;
    [0.45, 0.3, 0.25].forEach((part, n) => {
      const seg = a + bend * n * 0.5;
      px += Math.cos(seg) * len * part;
      py += Math.sin(seg) * len * part;
      out.push(place(px, py));
    });
    return { points: out, w: f.w * scale, angle: angle + a + bend };
  };
  return { wrist: { x, y }, fingers: FINGERS.map(chain), thumb: chain(THUMB, 4), place, scale };
}

const n1 = (v) => Math.round(v * 10) / 10;
const line = (pts) => "M" + pts.map((p) => `${n1(p.x)} ${n1(p.y)}`).join("L");

/** Fingertips count fully and the joint below them at 0.4, as in the app. */
export function fingertips(joints, frame) {
  const out = [];
  for (const f of [...joints.fingers, joints.thumb]) {
    const [, , dip, tip] = f.points;
    out.push({ x: (tip.x - frame.x) / frame.w, y: (tip.y - frame.y) / frame.h, weight: 1, confidence: 0.9 });
    out.push({ x: (dip.x - frame.x) / frame.w, y: (dip.y - frame.y) / frame.h, weight: 0.4, confidence: 0.9 });
  }
  return out;
}

/** Solid, cut-paper hand on a long arm. Returns SVG markup. */
export function drawHand(joints, anchor) {
  const { place, scale: k, wrist } = joints;
  const finger = (f) => {
    const d = line(f.points);
    const tip = f.points[3];
    const deg = n1(f.angle / RAD);
    const nw = f.w * 0.56;
    const nl = f.w * 0.62;
    return (
      `<path class="gap" d="${d}" stroke-width="${n1(f.w + 7 * k)}"/>` +
      `<path class="skin" d="${d}" stroke-width="${n1(f.w)}"/>` +
      `<rect class="nail" x="${n1(-nl * 0.45)}" y="${n1(-nw / 2)}" width="${n1(nl)}" height="${n1(nw)}" rx="${n1(nw * 0.46)}" transform="translate(${n1(tip.x)} ${n1(tip.y)}) rotate(${deg})"/>`
    );
  };
  const elbow = place(-230, 0);
  const lift = { x: lerp(anchor.x, elbow.x, 0.5), y: lerp(anchor.y, elbow.y, 0.5) };
  const hem = place(-52, 0);
  const cuff = place(-26, 0);
  const arm = `M${n1(anchor.x)} ${n1(anchor.y)}C${n1(lift.x)} ${n1(lift.y)} ${n1(elbow.x)} ${n1(elbow.y)} ${n1(hem.x)} ${n1(hem.y)}`;
  const palm = [place(2, 0), place(66, -2)];
  return (
    `<path class="skin" d="${line([hem, palm[0]])}" stroke-width="${n1(70 * k)}"/>` +
    `<path class="sleeve" d="${arm}" stroke-width="${n1(104 * k)}"/>` +
    `<path class="cuff" d="${line([hem, cuff])}" stroke-width="${n1(98 * k)}"/>` +
    joints.fingers.map(finger).reverse().join("") +
    `<path class="skin" d="${line(palm)}" stroke-width="${n1(106 * k)}"/>` +
    finger(joints.thumb) +
    // Melt the thumb's outline into the palm at its root.
    `<path class="skin" d="${line([place(48, -12), joints.thumb.points[0]])}" stroke-width="${n1(joints.thumb.w + 9 * k)}"/>`
  );
}

/** What the detector sees of the same hand: 21 dots and some lines. */
export function drawSkeleton(joints) {
  const chains = [...joints.fingers, joints.thumb];
  const bones = chains.map((f) => line([joints.wrist, ...f.points])).join("");
  const dots = chains
    .flatMap((f) => f.points.map((p, i) => [p, i]))
    .map(([p, i]) => `<circle class="${i === 3 ? "tip" : i === 2 ? "dip" : "joint"}" cx="${n1(p.x)}" cy="${n1(p.y)}" r="${i === 3 ? 7 : i === 2 ? 4.5 : 3}"/>`)
    .join("");
  return `<path class="bone" d="${bones}"/><circle class="joint" cx="${n1(joints.wrist.x)}" cy="${n1(joints.wrist.y)}" r="4"/>${dots}`;
}

/* ---------- Mouth ---------- */

/** Lips in a 240 by 160 box. `open` 0 to 1, `smile` -1 to 1, `press` 0 to 1. */
export function lips({ open = 0, smile = 0, press = 0 }) {
  const wide = lerp(1, 0.72, open) * lerp(1, 0.86, press);
  const cx = 120;
  const cy = 74;
  const L = cx - 104 * wide;
  const R = cx + 104 * wide;
  const corner = cy - smile * 16 + open * 6;
  const up = lerp(lerp(40, 24, press), 50, open);
  const down = lerp(lerp(46, 26, press), 78, open);
  const gapUp = lerp(2, 24, open);
  const gapDown = lerp(4, 46, open);
  const top = cy - up;
  const p = 34 * wide;
  const outer =
    `M${n1(L)} ${n1(corner)}C${n1(L + 30)} ${n1(top + 16)} ${n1(cx - p - 22)} ${n1(top)} ${n1(cx - p)} ${n1(top)}` +
    `C${n1(cx - p + 16)} ${n1(top)} ${n1(cx - 12)} ${n1(top + 12)} ${cx} ${n1(top + 13)}` +
    `C${n1(cx + 12)} ${n1(top + 12)} ${n1(cx + p - 16)} ${n1(top)} ${n1(cx + p)} ${n1(top)}` +
    `C${n1(cx + p + 22)} ${n1(top)} ${n1(R - 30)} ${n1(top + 16)} ${n1(R)} ${n1(corner)}` +
    `C${n1(R - 26)} ${n1(cy + down)} ${n1(cx + 40)} ${n1(cy + down + 6)} ${cx} ${n1(cy + down + 6)}` +
    `C${n1(cx - 40)} ${n1(cy + down + 6)} ${n1(L + 26)} ${n1(cy + down)} ${n1(L)} ${n1(corner)}Z`;
  const il = L + 14;
  const ir = R - 14;
  const inner =
    `M${n1(il)} ${n1(corner)}C${n1(il + 40)} ${n1(cy - gapUp)} ${n1(cx - 20)} ${n1(cy - gapUp + 6)} ${cx} ${n1(cy - gapUp + 6)}` +
    `C${n1(cx + 20)} ${n1(cy - gapUp + 6)} ${n1(ir - 40)} ${n1(cy - gapUp)} ${n1(ir)} ${n1(corner)}` +
    `C${n1(ir - 34)} ${n1(cy + gapDown + 4)} ${n1(cx + 30)} ${n1(cy + gapDown + 6)} ${cx} ${n1(cy + gapDown + 6)}` +
    `C${n1(cx - 30)} ${n1(cy + gapDown + 6)} ${n1(il + 34)} ${n1(cy + gapDown + 4)} ${n1(il)} ${n1(corner)}Z`;
  return { outer, inner, teeth: { y: cy - gapUp + 2, h: 20 * open } };
}

export { ease };
