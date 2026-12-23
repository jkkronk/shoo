// Homepage behaviour: the hand, the eyes that follow it, and the reminder.
import { clamp, lerp, configFor, Detector, HITS, handJoints, fingertips, drawHand, drawSkeleton, lips } from "./scene.js";

const $ = (id) => document.getElementById(id);
const all = (sel, root = document) => [...root.querySelectorAll(sel)];
const pick = (list) => list[Math.floor(Math.random() * list.length)];
const calm = matchMedia("(prefers-reduced-motion: reduce)");
const FRAME = 1000 / 12; // the app looks at up to 12 frames a second

/* ---------- What it says (Shoo/Alerting/StopMessages.swift) ---------- */

const HEADLINES = ["Gotcha!", "Busted!", "Caught ya!", "Aha!", "Spotted!", "Hand!", "Nope!", "Gotcha again!", "There it is!", "Seen it!"];
const lines = all(".lines li");
const SHOWN_FOR = 2500; // the app's defaults: on screen for 2.5 s, at least 5 s apart
const COOLDOWN = 5000;

const reminder = $("reminder");
let hideTimer = 0;
let saidLine = null;

function remind({ snapshot = null, line = pick(lines), quiet = false } = {}) {
  clearTimeout(hideTimer);
  saidLine?.classList.remove("said");
  saidLine = line;
  line.classList.add("said");
  $("headline").textContent = pick(HEADLINES);
  $("message").textContent = line.textContent;
  $("shot").hidden = !snapshot;
  $("shot-hand").toggleAttribute("hidden", Boolean(snapshot));
  $("shot").replaceChildren(...(snapshot ? [snapshot] : []));
  reminder.setAttribute("role", quiet ? "presentation" : "status");
  reminder.hidden = false;
  void reminder.offsetWidth; // let the fade start from the hidden state
  reminder.classList.add("on");
  hideTimer = setTimeout(dismiss, SHOWN_FOR);
}

function dismiss() {
  clearTimeout(hideTimer);
  if (reminder.matches(":hover") || reminder.contains(document.activeElement)) {
    hideTimer = setTimeout(dismiss, 600);
    return;
  }
  putAway();
}

function putAway() {
  clearTimeout(hideTimer);
  if (reminder.contains(document.activeElement)) document.activeElement.blur();
  reminder.classList.remove("on");
  saidLine?.classList.remove("said");
  hideTimer = setTimeout(() => (reminder.hidden = true), 240);
}

$("dismiss").addEventListener("click", putAway);
$("snooze").addEventListener("click", () => {
  putAway();
  snooze(5); // what the button on the real reminder does
});

/* ---------- Watching, snoozed, off ---------- */

const app = { watching: true, snoozedUntil: 0, count: 0 };
const awake = () => app.watching && !app.snoozedUntil;
let snoozeTimer = 0;
const clockTime = (d) => d.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });

function showState() {
  const on = awake();
  const text = !app.watching ? "Paused" : app.snoozedUntil ? `Snoozed until ${clockTime(new Date(app.snoozedUntil))}` : "Watching";
  $("state").textContent = text;
  $("dot").classList.toggle("idle", !on);
  $("watch").checked = app.watching;
  $("watch-row").hidden = Boolean(app.snoozedUntil);
  $("snoozes").hidden = !on;
  $("resume").hidden = !app.snoozedUntil;
  document.body.classList.toggle("is-off", !on);
  $("dare").textContent = on ? "Go on, touch the face" : "Wake Shoo up";
  const n = app.count;
  $("today").hidden = $("tally").hidden = n === 0;
  $("today").textContent = `${n} reminder${n === 1 ? "" : "s"} today`;
  $("tally").textContent = `You were caught ${n === 1 ? "once" : n === 2 ? "twice" : `${n} times`} on this page. Nobody was told.`;
  hero?.wake();
}

function snooze(minutes) {
  clearTimeout(snoozeTimer);
  app.snoozedUntil = Date.now() + minutes * 60000;
  snoozeTimer = setTimeout(resume, minutes * 60000);
  showState();
}

function resume() {
  clearTimeout(snoozeTimer);
  app.watching = true;
  app.snoozedUntil = 0;
  showState();
}

const menu = $("menu");
const status = $("status");
status.parentElement.hidden = false;
function toggleMenu(open) {
  menu.hidden = !open;
  status.setAttribute("aria-expanded", String(open));
}
status.addEventListener("click", () => toggleMenu(menu.hidden));
document.addEventListener("pointerdown", (e) => {
  if (!menu.hidden && !e.target.closest(".status")) toggleMenu(false);
});
document.addEventListener("keydown", (e) => {
  if (e.key !== "Escape") return;
  if (!reminder.hidden) putAway();
  if (!menu.hidden) {
    toggleMenu(false);
    status.focus();
  }
});
$("watch").addEventListener("change", (e) => {
  app.watching = e.target.checked;
  showState();
});
all("[data-min]").forEach((b) => b.addEventListener("click", () => {
  snooze(Number(b.dataset.min));
  $("resume").focus();
}));
$("resume").addEventListener("click", () => {
  resume();
  $("watch").focus();
});
$("quit").addEventListener("click", () => {
  app.watching = false;
  app.snoozedUntil = 0;
  clearTimeout(snoozeTimer);
  toggleMenu(false);
  showState();
});
all("a", menu).forEach((a) => a.addEventListener("click", () => toggleMenu(false)));

/* ---------- A hand that follows a point ---------- */

class Hand {
  constructor(tip) {
    this.tip = { ...tip };
    this.speed = { x: 0, y: 0 };
    this.pinch = 0;
    this.angle = null;
    this.drum = 0;
  }

  /** Ease towards a target. `stiff` is how eagerly. Returns true while still moving. */
  step(dt, target, stiff) {
    const k = calm.matches ? 1 : 1 - Math.exp(-stiff * dt);
    const dx = target.x - this.tip.x;
    const dy = target.y - this.tip.y;
    this.tip.x += dx * k;
    this.tip.y += dy * k;
    this.pinch += (target.pinch - this.pinch) * (calm.matches ? 1 : 1 - Math.exp(-9 * dt));
    return Math.abs(dx) + Math.abs(dy) > 0.4 || Math.abs(target.pinch - this.pinch) > 0.01;
  }

  /** Joints with the three longest fingertips centred on the tip. */
  joints(shoulder, scale) {
    const angle = Math.atan2(this.tip.y - shoulder.y, this.tip.x - shoulder.x);
    const pose = { x: 0, y: 0, angle, scale, pinch: this.pinch, drum: this.drum };
    const at0 = handJoints(pose);
    let cx = 0;
    let cy = 0;
    for (const f of at0.fingers.slice(0, 3)) {
      cx += f.points[3].x / 3;
      cy += f.points[3].y / 3;
    }
    return handJoints({ ...pose, x: this.tip.x - cx, y: this.tip.y - cy });
  }
}

const smooth = (t) => t * t * (3 - 2 * t);

/** Runs `tick` on animation frames, but only while `el` is on screen and work remains. */
class Loop {
  constructor(el, tick) {
    this.tick = tick;
    this.running = this.visible = false;
    this.last = 0;
    new IntersectionObserver(([e]) => {
      this.visible = e.isIntersecting;
      this.wake();
    }).observe(el);
    document.addEventListener("visibilitychange", () => this.wake());
  }

  wake() {
    if (this.running || !this.visible || document.hidden) return;
    this.running = true;
    this.last = performance.now();
    requestAnimationFrame((t) => this.frame(t));
  }

  frame(now) {
    if (!this.visible || document.hidden) return void (this.running = false);
    const dt = clamp((now - this.last) / 1000, 0, 0.05);
    this.last = now;
    if (this.tick(dt, now) === false) return void (this.running = false);
    requestAnimationFrame((t) => this.frame(t));
  }
}

/* ---------- Hero ---------- */

class Hero {
  constructor(root) {
    this.root = root;
    this.arm = $("arm");
    this.eyes = all(".eye", root).map((el) => ({ el, pupil: el.querySelector(".pupil"), lid: el.querySelector(".lid"), low: el.querySelector(".low"), x: -10, y: 18 }));
    this.nose = root.querySelector(".nose");
    this.mouth = root.querySelector(".mouth");
    this.lips = this.mouth.querySelector(".lips");
    this.gaps = all(".gap-path", this.mouth);
    this.teeth = this.mouth.querySelector(".teeth");
    this.detector = new Detector(0.25); // on the relaxed side: this hand lives next to the mouth
    this.look = null; // where the pointer is, for the eyes
    this.goal = null; // where the pointer wants the hand, when it is over the face
    this.script = null; // a hand movement that plays by itself
    this.expression = { open: 0, smile: 0.35, press: 0, lid: 0.3, wide: 0 };
    this.nextFrame = this.readyAt = this.sulkUntil = this.blinkAt = 0;
    this.touched = false;

    this.measure();
    this.hand = new Hand(this.rest());
    new ResizeObserver(() => {
      this.measure();
      if (!this.goal && !this.script) Object.assign(this.hand.tip, this.rest());
      this.loop.wake();
    }).observe(root);
    this.loop = new Loop(root, (dt, now) => this.tick(dt, now));

    const move = (e) => {
      const r = root.getBoundingClientRect();
      const p = { x: e.clientX - r.left, y: e.clientY - r.top };
      this.look = p;
      const over = this.overFace(p) && !e.target.closest("a, button, .menu, .bar, .copy");
      this.goal = over ? p : null;
      if (over) {
        this.touched = true;
        this.script = null;
      }
      this.loop.wake();
    };
    root.addEventListener("pointermove", move);
    root.addEventListener("pointerdown", move);
    root.addEventListener("pointerleave", (e) => {
      if (e.pointerType === "mouse") this.goal = this.look = null; // touches also "leave", on lift-off
    });
    root.addEventListener("pointerup", (e) => {
      if (e.pointerType !== "mouse") setTimeout(() => (this.goal = null), 1400);
    });
    root.addEventListener("pointercancel", () => (this.goal = null));
  }

  wake() {
    this.loop.wake();
  }

  measure() {
    const o = this.root.getBoundingClientRect();
    const box = (el) => {
      const r = el.getBoundingClientRect();
      return { x: r.left - o.left, y: r.top - o.top, w: r.width, h: r.height };
    };
    this.size = { w: o.width, h: o.height };
    this.stacked = o.width <= 640;
    this.eyeBoxes = this.eyes.map((e) => box(e.el));
    this.noseBox = box(this.nose);
    this.mouthBox = box(this.mouth);
    this.faceBox = box($("face"));
    const [a, b] = this.eyeBoxes;
    const face = { x: a.x, y: a.y, w: b.x + b.w - a.x, h: this.mouthBox.y + this.mouthBox.h - a.y };
    this.area = face;
    // A camera frame around the face, so the detector's fractions mean what they mean in the app.
    this.frame = { x: face.x - face.w * 0.3, y: face.y - face.h * 0.1, w: face.w * 1.6, h: face.h * 1.2 };
    const norm = (r) => ({ x: (r.x - this.frame.x) / this.frame.w, y: (r.y - this.frame.y) / this.frame.h, w: r.w / this.frame.w, h: r.h / this.frame.h });
    const m = this.mouthBox;
    const n = this.noseBox;
    this.regions = {
      mouth: norm({ x: m.x + m.w * 0.17, y: m.y + m.h * 0.26, w: m.w * 0.66, h: m.h * 0.44 }),
      nose: norm({ x: n.x + n.w * 0.12, y: n.y + n.h * 0.45, w: n.w * 0.62, h: n.h * 0.42 }),
      chin: norm({ x: face.x, y: m.y + m.h * 0.92, w: face.w, h: m.h }),
    };
    const u = a.w;
    this.scale = (this.stacked ? 0.0043 : 0.0037) * u;
    this.anchor = this.stacked ? { x: o.width + u * 0.5, y: this.faceBox.y + this.faceBox.h * 1.02 } : { x: o.width - u * 0.1, y: o.height + u * 0.55 };
    this.shoulder = this.stacked ? { x: o.width + u * 0.7, y: this.faceBox.y + this.faceBox.h * 0.9 } : { x: o.width + u * 0.25, y: o.height + u * 0.1 };
    this.bite = { x: m.x + m.w * 0.6, y: m.y + m.h * 0.5 };
  }

  rest() {
    const u = this.eyeBoxes[0].w;
    return this.stacked ? { x: this.size.w - u * 0.34, y: this.faceBox.y + this.faceBox.h * 0.56, pinch: 0 } : { x: this.size.w - u * 0.46, y: Math.min(this.size.h - u * 0.34, this.mouthBox.y + this.mouthBox.h * 1.16), pinch: 0 };
  }

  overFace(p) {
    const a = this.area;
    return p.x > a.x - a.w * 0.06 && p.y > a.y + a.h * 0.12;
  }

  /** Let the hand creep up to the mouth by itself. */
  creep(byRequest) {
    const from = { ...this.hand.tip };
    const m = this.mouthBox;
    const hover = { x: Math.min(m.x + m.w * 1.32, this.size.w - m.w * 0.12), y: this.bite.y + m.h * 0.75 };
    this.script = { from, hover, started: performance.now(), byRequest };
    this.readyAt = 0;
    this.wake();
  }

  scripted(now) {
    const s = this.script;
    const t = (now - s.started) / 1000;
    const quick = calm.matches ? 0 : 1;
    if (t < 1.1 * quick) {
      const k = smooth(t / 1.1);
      return { x: lerp(s.from.x, s.hover.x, k), y: lerp(s.from.y, s.hover.y, k), pinch: 0.1 };
    }
    if (t < 1.75 * quick) return { ...s.hover, pinch: 0.25 }; // second thoughts
    if (t < 6) {
      const k = quick ? smooth(clamp((t - 1.75) / 0.4, 0, 1)) : 1;
      return { x: lerp(s.hover.x, this.bite.x, k), y: lerp(s.hover.y, this.bite.y, k), pinch: k };
    }
    this.script = null;
    return this.rest();
  }

  caught(now, quiet) {
    app.count += 1;
    this.readyAt = now + COOLDOWN;
    this.sulkUntil = now + SHOWN_FOR;
    this.script = null;
    this.draw();
    remind({ snapshot: this.snapshot(), quiet });
    showState();
  }

  tick(dt, now) {
    const sulking = now < this.sulkUntil;
    let target;
    let stiff = 11;
    if (sulking && now > this.sulkUntil - SHOWN_FOR + 260) {
      target = this.rest();
      stiff = 7;
    } else if (this.script) {
      target = this.scripted(now);
      stiff = 20;
    } else if (this.goal) {
      const d = Math.hypot(this.goal.x - this.bite.x, this.goal.y - this.bite.y) / this.mouthBox.w;
      target = { ...this.goal, pinch: smooth(clamp(1.25 - d, 0, 1)) };
    } else {
      target = this.rest();
      stiff = 9;
    }
    const moving = this.hand.step(dt, target, stiff);
    const resting = !this.goal && !this.script;
    this.hand.drum = resting && !sulking && !calm.matches ? (now / 1000) * 5.2 : 0;

    this.joints = this.hand.joints(this.shoulder, this.scale);
    if (now >= this.nextFrame) {
      this.nextFrame = now + FRAME;
      const hit = this.detector.ingest(this.regions, fingertips(this.joints, this.frame));
      if (hit && this.detector.due && awake() && now >= this.readyAt) this.caught(now, !this.touched && !this.script?.byRequest);
    }

    this.emote(dt, now, sulking);
    this.draw();
    // At rest with reduced motion there is nothing left to animate.
    if (calm.matches && !moving && !this.script && !sulking) return false;
    return true;
  }

  emote(dt, now, sulking) {
    const e = this.expression;
    const away = (p) => Math.hypot(p.x - this.bite.x, p.y - this.bite.y) / this.mouthBox.w;
    const far = away(this.rest()) * 0.95;
    const near = clamp((far - away(this.hand.tip)) / Math.max(0.2, far - 0.35), 0, 1); // 0 at rest, 1 at the lips
    const on = awake();
    const shout = sulking && on;
    const goal = {
      open: shout ? 1 : on ? 0 : near * 0.55,
      smile: shout ? 0 : on ? lerp(0.35, -0.5, near) : 0.5,
      press: shout || !on ? 0 : near,
      lid: on ? (shout ? 0 : 0.3 + near * 0.12) : app.watching ? 0.72 : 1,
      wide: shout ? 1 : 0,
    };
    if (on && !shout && !calm.matches) {
      if (now > this.blinkAt + 130) this.blinkAt = now + 2200 + Math.random() * 3600;
      else if (now > this.blinkAt) goal.lid = 1;
    }
    const k = calm.matches ? 1 : 1 - Math.exp(-16 * dt);
    const fast = calm.matches ? 1 : 1 - Math.exp(-34 * dt);
    for (const key in goal) e[key] += (goal[key] - e[key]) * (key === "lid" || shout ? fast : k);

    const seen = this.goal || this.script || sulking || !this.look ? this.hand.tip : this.look;
    this.eyes.forEach((eye, i) => {
      const b = this.eyeBoxes[i];
      const dx = seen.x - (b.x + b.w / 2);
      const dy = seen.y - (b.y + b.h / 2);
      const d = Math.hypot(dx, dy) || 1;
      const r = 27 * Math.min(1, d / (b.w * 0.7));
      eye.x += ((dx / d) * r - eye.x) * k;
      eye.y += ((dy / d) * r - eye.y) * k;
    });
  }

  draw() {
    const e = this.expression;
    for (const eye of this.eyes) {
      const s = lerp(1, 0.62, e.wide);
      eye.pupil.setAttribute("transform", `translate(${(100 - 100 * s + eye.x).toFixed(1)} ${(100 - 100 * s + eye.y).toFixed(1)}) scale(${s.toFixed(3)})`);
      eye.lid.setAttribute("transform", `translate(0 ${lerp(-138, -40, e.lid).toFixed(1)})`);
      eye.low.setAttribute("y", lerp(170, 124, clamp((e.lid - 0.55) / 0.45, 0, 1)).toFixed(1));
    }
    const l = lips(e);
    this.lips.setAttribute("d", l.outer);
    this.gaps.forEach((g) => g.setAttribute("d", l.inner));
    this.teeth.setAttribute("y", (l.teeth.y - 8).toFixed(1));
    this.teeth.setAttribute("height", (l.teeth.h ? l.teeth.h + 8 : 0).toFixed(1));
    if (this.joints) this.arm.innerHTML = drawHand(this.joints, this.anchor);
  }

  /** The little photo in the reminder: a still of this scene, cropped to the evidence. */
  snapshot() {
    const NS = "http://www.w3.org/2000/svg";
    const svg = document.createElementNS(NS, "svg");
    const side = this.area.w * 0.6;
    const m = this.mouthBox;
    const x = m.x + m.w / 2 - side * 0.44;
    const y = m.y + m.h * 0.5 - side * 0.62;
    svg.setAttribute("viewBox", `${x} ${y} ${side} ${side}`);
    const bg = document.createElementNS(NS, "rect");
    for (const [k, v] of Object.entries({ x, y, width: side, height: side, class: "skin-fill" })) bg.setAttribute(k, v);
    svg.append(bg);
    const place = (el, b) => {
      const copy = el.cloneNode(true);
      copy.removeAttribute("class");
      const g = document.createElementNS(NS, "g");
      g.setAttribute("class", el.getAttribute("class") === "nose" ? "nose-copy" : "");
      for (const [k, v] of Object.entries({ x: b.x, y: b.y, width: b.w, height: b.h, overflow: "visible" })) copy.setAttribute(k, v);
      g.append(copy);
      svg.append(g);
    };
    this.eyes.forEach((e, i) => place(e.el, this.eyeBoxes[i]));
    place(this.nose, this.noseBox);
    place(this.mouth, this.mouthBox);
    const hand = document.createElementNS(NS, "g");
    hand.setAttribute("class", "arm-copy");
    hand.innerHTML = this.arm.innerHTML;
    svg.append(hand);
    return svg;
  }
}

let hero = null;
hero = new Hero($("top"));

const dare = $("dare");
dare.hidden = false;
dare.addEventListener("click", () => {
  if (!awake()) return resume();
  hero.creep(true);
});
// Without a prod from the visitor, the hand gives in on its own after a moment.
if (!calm.matches) {
  setTimeout(() => {
    if (!hero.touched && !hero.script && awake() && hero.loop.visible && app.count === 0) hero.creep(false);
  }, 1500);
}

/* ---------- Fifty lines ---------- */

const say = $("say");
say.hidden = false;
say.addEventListener("click", () => remind());
document.querySelector(".lines ul").addEventListener("click", (e) => {
  const line = e.target.closest("li");
  if (line) remind({ line });
});

/* ---------- X-ray ---------- */

class Xray {
  constructor(svg) {
    this.svg = svg;
    this.frame = { x: 0, y: 0, w: 960, h: 540 };
    const norm = (x, y, w, h) => ({ x: x / 960, y: y / 540, w: w / 960, h: h / 540 });
    this.face = { mouth: norm(364, 352, 132, 60), nose: norm(392, 210, 62, 100), chin: norm(300, 424, 260, 62) };
    this.detector = new Detector(0.5);
    this.hand = new Hand({ x: 700, y: 430 });
    this.goal = null;
    this.nextFrame = 0;
    this.loop = new Loop(svg, (dt, now) => this.tick(dt, now));
    const move = (e) => {
      const r = svg.getBoundingClientRect();
      this.goal = { x: ((e.clientX - r.left) / r.width) * 960, y: ((e.clientY - r.top) / r.height) * 540 };
      this.used = true;
      this.loop.wake();
    };
    svg.addEventListener("pointermove", move);
    svg.addEventListener("pointerdown", move);
    svg.addEventListener("pointerleave", (e) => {
      if (e.pointerType === "mouse") this.goal = null;
    });
    this.setSensitivity(0.5);
    this.show(null);
    this.pose(); // so there is something to see before the first frame
  }

  pose() {
    const joints = this.hand.joints({ x: 1010, y: 640 }, 1.12);
    $("skeleton").innerHTML = drawSkeleton(joints);
    return joints;
  }

  setSensitivity(s) {
    const c = (this.detector.config = configFor(s));
    const regions = this.detector.regions(this.face);
    for (const name of ["mouth", "nose"]) {
      const b = regions[name];
      const set = (el, grow, round) => {
        const a = { x: (b.x - grow) * 960, y: (b.y - grow) * 540, width: (b.w + 2 * grow) * 960, height: (b.h + 2 * grow) * 540, rx: round * 960, ry: round * 540 };
        for (const k in a) el.setAttribute(k, a[k].toFixed(1));
      };
      set($(`box-${name}`), 0, 0);
      set($(`reach-${name}`), c.reach, c.reach);
    }
    $("lead-nose").setAttribute("d", `M190 259H${(regions.nose.x * 960).toFixed(1)}`);
    $("lead-mouth").setAttribute("d", `M190 381H${(regions.mouth.x * 960).toFixed(1)}`);
    $("mark").style.left = $("mark-text").style.left = `${c.enter * 100}%`;
    const wait = {
      5: "Five frames in a row before it speaks, just under half a second.",
      6: "Six frames in a row before it speaks, about half a second.",
      7: "Seven frames in a row before it speaks, just over half a second.",
      8: "Eight frames in a row before it speaks, about two thirds of a second.",
    };
    $("effect").textContent = wait[c.frames + HITS - 1];
    this.loop?.wake();
  }

  /** With nobody at the controls, the hand wanders in and out by itself. */
  wander(now) {
    if (calm.matches) return { x: 610, y: 440, pinch: 0.4 };
    const t = (now / 1000) % 9;
    const k = t < 3 ? smooth(t / 3) : t < 5 ? 1 : t < 7 ? 1 - smooth((t - 5) / 2) : 0;
    return { x: lerp(720, 452, k), y: lerp(420, 392, k) + Math.sin(now / 700) * 6, pinch: k * 0.9 };
  }

  tick(dt, now) {
    const g = this.goal;
    const target = g ? { ...g, pinch: smooth(clamp(1.4 - Math.hypot(g.x - 430, g.y - 380) / 150, 0, 1)) } : this.wander(now);
    const moving = this.hand.step(dt, target, g ? 14 : 8);
    const joints = this.pose();
    if (now >= this.nextFrame) {
      this.nextFrame = now + FRAME;
      const hit = this.detector.ingest(this.face, fingertips(joints, this.frame));
      this.show(this.detector.due ? hit : null);
    }
    return !(calm.matches && !moving && !g);
  }

  show(hit) {
    const d = this.detector;
    const score = Math.max(d.mouth, d.nose);
    const frames = Math.max(d.sustainedMouth, d.sustainedNose);
    $("level").style.scale = `${score.toFixed(3)} 1`;
    $("level").classList.toggle("hot", Boolean(hit));
    $("box-mouth").classList.toggle("hot", hit === "mouth");
    $("box-nose").classList.toggle("hot", hit === "nose");
    const text = hit === "mouth" ? "That’s a reminder. Mouth."
      : hit === "nose" ? "That’s a reminder. Nose."
      : frames > 0 ? "Hold on…"
      : score > 0.06 ? "Close. Still your business."
      : "Nothing near. Nothing to say.";
    if ($("verdict").textContent !== text) $("verdict").textContent = text;
  }
}

const xray = new Xray($("xray"));
$("sensitivity").addEventListener("input", (e) => xray.setSensitivity(e.target.value / 100));

/* ---------- Clock ---------- */

function tellTime() {
  const now = new Date();
  $("clock").textContent = `${now.toLocaleDateString([], { weekday: "short" })} ${clockTime(now)}`;
  setTimeout(tellTime, 60000 - (now % 60000));
}
tellTime();
showState();
