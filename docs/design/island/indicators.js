// Lotse – Indikator der Insel: „Ringwelle mit Gesicht“, eine frei schwebende Form aus Licht, ein einziges Element, nichts
// darunter oder daneben: drei verflochtene Ringe, darin zwei Augen und ein Mund aus Licht. Eingaben sind nur, was die App heute
// schon hat: Zeit und der geglättete Pegel (ein Wert, kein Spektrum). Gezeichnet wird mit Canvas-2D-Aufrufen, die es in SwiftUI `Canvas` genauso gibt:
// Pfade, Kreise, Verläufe, Deckkraft, additives Mischen. Kein Weichzeichner, kein Shader.
(function () {
  'use strict';

  const TAU = Math.PI * 2;
  // Je Ton drei Farben: Gischt (vorn), Wasser, Tiefe.
  const TONES = {
    accent: [[166, 232, 208], [56, 189, 184], [72, 140, 240]],
    amber: [[255, 218, 150], [255, 181, 77], [255, 128, 56]],
    red: [[255, 150, 135], [240, 84, 74], [176, 42, 38]],
  };

  // amp: eigene Bewegung, gain: Reaktion auf die Stimme, speed: Phase in rad/s,
  // ping: Takt beim Arbeiten alle 1,6 s, blink: Kennung der Rückfrage, scan: Lauflicht beim Erkennen,
  // broken: Fehler, mark: Meldung einer Wache.
  const POSES = {
    listen:    { amp: 0.05,  gain: 1, speed: 2.2, ping: 0, blink: 0, scan: 0, broken: 0, mark: 0, tone: 'accent' },
    recognize: { amp: 0.07,  gain: 0, speed: 6.5, ping: 0, blink: 0, scan: 1, broken: 0, mark: 0, tone: 'accent' },
    work:      { amp: 0.09,  gain: 0, speed: 1.7, ping: 1, blink: 0, scan: 0, broken: 0, mark: 0, tone: 'accent' },
    confirm:   { amp: 0.04,  gain: 0, speed: 0.8, ping: 0, blink: 1, scan: 0, broken: 0, mark: 0, tone: 'amber' },
    rest:      { amp: 0.035, gain: 0, speed: 0,   ping: 0, blink: 0, scan: 0, broken: 0, mark: 0, tone: 'accent' },
    error:     { amp: 0,     gain: 0, speed: 0,   ping: 0, blink: 0, scan: 0, broken: 1, mark: 0, tone: 'red' },
    watch:     { amp: 0.035, gain: 0, speed: 0,   ping: 0, blink: 0, scan: 0, broken: 0, mark: 1, tone: 'accent' },
  };
  const KEYS = ['amp', 'gain', 'speed', 'ping', 'blink', 'scan', 'broken', 'mark'];
  const MOVING = { listen: true, recognize: true, work: true, confirm: true };

  const rgba = (c, a) => `rgba(${c[0] | 0},${c[1] | 0},${c[2] | 0},${a < 0 ? 0 : a > 1 ? 1 : a})`;
  const mix = (a, b, t) => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t];

  // ── Marken der Wache, dunkler Grund ──

  /** Wache: zwei Bögen über dem Ring, beim Erscheinen blitzen sie zweimal. */
  function marks(c, G, P) {
    if (P.mark < 0.02) return;
    const { cx, cy, R, u } = G;
    c.lineCap = 'round';
    for (let j = 0; j < 2; j++) {
      const r = R + (4.5 + 4.5 * j) * u * (1 + 0.3 * P.flash);
      c.strokeStyle = `rgba(3,16,20,${0.26 * P.mark})`; // dunkle Unterlage für helle Hintergründe
      c.lineWidth = Math.max(2, 2.8 * u);
      c.beginPath(); c.arc(cx, cy, r, -Math.PI * 0.72, -Math.PI * 0.28); c.stroke();
      c.strokeStyle = rgba(P.rgb[0], [0.85, 0.5][j] * P.mark * (0.7 + 0.3 * P.flash));
      c.lineWidth = Math.max(1, 1.3 * u);
      c.beginPath(); c.arc(cx, cy, r, -Math.PI * 0.72, -Math.PI * 0.28); c.stroke();
    }
  }

  /** Dunkler, weicher Grund: trägt das Licht über hellen Fenstern, über dunklen verschwindet er. */
  function shade(c, G, strength, reach) {
    const { cx, cy, R } = G;
    const g = c.createRadialGradient(cx, cy, 0, cx, cy, R * reach);
    g.addColorStop(0, `rgba(6,30,42,${strength})`);
    g.addColorStop(0.72, `rgba(5,24,34,${strength * 0.92})`);
    g.addColorStop(0.9, `rgba(5,24,34,${strength * 0.4})`);
    g.addColorStop(1, 'rgba(5,24,34,0)');
    c.fillStyle = g;
    c.beginPath(); c.arc(cx, cy, R * reach, 0, TAU); c.fill();
  }


  // ── Ringwelle. Drei Ringe, verflochten wie ein Tau; die Stimme läuft von oben nach beiden Seiten um den Ring. ──
  function ringwelle(c, G, P, L) {
    const { cx, cy, R, u } = G;
    shade(c, G, 0.66, 0.98);
    const reach = R * (1.3 + 0.2 * P.glow);
    const g = c.createRadialGradient(cx, cy, R * 0.25, cx, cy, reach);
    g.addColorStop(0, rgba(P.rgb[1], 0));
    g.addColorStop(0.48, rgba(P.rgb[1], (0.22 + 0.3 * P.glow + 0.25 * P.blink * P.pulse) * P.dim));
    g.addColorStop(1, rgba(P.rgb[2], 0));
    c.fillStyle = g;
    c.beginPath(); c.arc(cx, cy, reach, 0, TAU); c.fill();

    const N = 72, broken = P.broken > 0.5, own = 1.1 * P.amp * (1 - 0.5 * P.gain);
    c.lineCap = 'round'; c.lineJoin = 'round';
    for (let i = 0; i < (broken ? 1 : 3); i++) {
      const path = new Path2D();
      let pen = false;
      for (let n = 0; n <= N; n++) {
        const a = Math.min(n, N - n) / (N / 2); // 0 oben … 1 unten
        if (broken && a > 0.78) { pen = false; continue; } // Fehler: der Ring ist unten offen
        const phi = n / N * TAU;
        const r = R * (0.76 + 0.05 * P.gain * L.slow
          + own * Math.sin(3 * phi + (i === 1 ? -1 : 1) * P.phase * (0.8 + 0.25 * i) + i * 2.1)
          + 0.2 * P.gain * L.at(Math.round(a * 20)) * Math.sin((4 + i) * phi - P.phase * (1.3 + 0.3 * i) + i * 1.7));
        const x = cx + Math.sin(phi) * r, y = cy - Math.cos(phi) * r;
        if (pen) path.lineTo(x, y); else path.moveTo(x, y);
        pen = true;
      }
      const tone = broken ? P.rgb[0] : P.rgb[2 - i];
      c.globalCompositeOperation = 'source-over';
      c.strokeStyle = `rgba(3,16,20,${0.3 * P.dim})`; // dunkle Unterlage für helle Hintergründe
      c.lineWidth = 3.6 * u; c.stroke(path);
      c.globalCompositeOperation = 'lighter';
      c.strokeStyle = rgba(mix(tone, [255, 255, 255], 0.25 * i), broken ? 1 : [0.6, 0.8, 1][i] * P.dim);
      c.lineWidth = Math.max(1, (broken ? 1.5 : [1.2, 1.3, 1.6][i]) * u); c.stroke(path);
    }
    // Erkennen und Arbeiten: ein Licht läuft auf dem Ring um
    const ride = Math.max(P.ping, P.scan);
    if (ride > 0.02) {
      const phi = (P.ping >= P.scan ? P.pingPos : P.scanPos) * TAU;
      const x = cx + Math.sin(phi) * R * 0.76, y = cy - Math.cos(phi) * R * 0.76;
      const h = c.createRadialGradient(x, y, 0, x, y, 7 * u);
      h.addColorStop(0, `rgba(255,252,244,${0.9 * ride})`);
      h.addColorStop(0.35, rgba(P.rgb[0], 0.4 * ride));
      h.addColorStop(1, rgba(P.rgb[0], 0));
      c.fillStyle = h;
      c.beginPath(); c.arc(x, y, 7 * u, 0, TAU); c.fill();
    }
    c.globalCompositeOperation = 'source-over';
  }

  /** Das Gesicht aus Licht: zwei Augen und ein Mund; der Ausdruck folgt dem Zustand. */
  function face(c, G, P, L) {
    const { cx, cy, R, u } = G;
    // Gewichte der Zustände (0…1, geglättet): daraus mischt sich der Ausdruck, Übergänge kommen von selbst.
    const w = P.w, hear = w.listen, think = w.recognize + w.work, ask = w.confirm, worry = w.error, alert = w.watch;
    const calm = w.rest;
    const drift = P.still ? 0.7 : Math.sin(P.now * 0.8);              // Arbeiten: der Blick wandert langsam hin und her
    const blink = P.now % 4.6;                                        // alle 4,6 s ein Lidschlag von 160 ms
    const lid = P.still || blink > 0.16 ? 1 : 1 - 0.88 * Math.sin(blink / 0.16 * Math.PI);
    const voice = P.still ? 0 : L.fast;

    const gx = R * (0.09 * w.work * drift + 0.08 * w.recognize);      // nachdenken: zur Seite und nach oben
    const gy = R * (-0.05 * think + 0.03 * worry);
    const tall = (1 + 0.22 * hear + 0.14 * hear * voice + 0.4 * alert + 0.2 * alert * P.flash - 0.16 * worry) * lid;
    const wide = 1 + 0.15 * alert;
    const glowing = (0.6 + 0.4 * P.dim) * (1 - 0.15 * worry);
    const ink = mix([255, 252, 244], P.rgb[0], 0.15 + 0.3 * worry + 0.2 * ask);

    c.save();
    c.translate(cx, cy);
    c.rotate(0.14 * ask);                                             // Rückfrage: der Kopf legt sich schief
    c.globalCompositeOperation = 'lighter';
    for (const side of [-1, 1]) {
      const raised = side > 0 ? ask : 0;                              // … und ein Auge hebt sich
      const x = side * R * 0.25 + gx, y = -R * 0.1 + gy - R * 0.06 * raised;
      const rx = R * 0.075 * wide, ry = Math.max(0.6, R * 0.105 * tall * (1 + 0.18 * raised));
      const halo = c.createRadialGradient(x, y, 0, x, y, R * 0.26);
      halo.addColorStop(0, rgba(P.rgb[0], (0.34 + 0.2 * hear * voice) * glowing));
      halo.addColorStop(1, rgba(P.rgb[0], 0));
      c.fillStyle = halo;
      c.beginPath(); c.arc(x, y, R * 0.26, 0, TAU); c.fill();
      c.fillStyle = rgba(ink, 0.96 * glowing);
      c.beginPath(); c.ellipse(x, y, rx, ry, 0, 0, TAU); c.fill();
    }
    // Mund: ein kurzer Bogen (zufrieden nach oben, besorgt nach unten, nachdenklich gerade und zur Seite), bei der Rückfrage ein kleines „o“
    const mx = gx * 0.5 + R * 0.035 * think, my = R * 0.25;
    const half = R * (0.11 + 0.04 * calm + 0.03 * hear + 0.02 * hear * voice - 0.03 * think - 0.02 * worry);
    const bend = R * (0.075 * calm + 0.05 * hear - 0.065 * worry);
    c.lineCap = 'round';
    c.lineWidth = Math.max(1.1, 1.5 * u);
    c.strokeStyle = rgba(ink, 0.92 * glowing * (1 - ask));
    c.beginPath(); c.moveTo(mx - half, my - bend * 0.5); c.quadraticCurveTo(mx, my + bend, mx + half, my - bend * 0.5); c.stroke();
    if (ask > 0.02) {
      c.strokeStyle = rgba(ink, 0.92 * glowing * ask);
      c.beginPath(); c.ellipse(mx, my, R * 0.05, R * 0.06, 0, 0, TAU); c.stroke();
    }
    c.restore();
  }


  class Indicator {
    /** `box`: { w, h } der Zeichenfläche in Punkten, `top`: Abstand der Form vom oberen Rand, `R`: fester Radius (sonst je Bild). */
    constructor(canvas, box) {
      this.canvas = canvas;
      this.box = box;
      this.ctx = canvas.getContext('2d');
      this.mode = 'rest';
      this.tone = null;
      this.pose = Object.assign({}, POSES.rest, { phase: 1.3, rgb: TONES.accent.map(c => c.slice()), w: { listen: 0, recognize: 0, work: 0, confirm: 0, rest: 1, error: 0, watch: 0 } });
      this.wake = 0;
      this.flashAt = -10;
      this.dpr = 0;
      this.drawn = '';
      this.lastR = 0;
    }

    /** `tone` überschreibt die Farbe des Zustands (Bernstein, solange auf eine Rückfrage geantwortet wird). */
    set(mode, tone) {
      if (mode === this.mode && (tone || null) === this.tone) return;
      if (mode === 'watch' && this.mode !== 'watch') this.flashAt = performance.now() / 1000;
      this.mode = mode;
      this.tone = tone || null;
      this.wake = performance.now() / 1000 + 1.4;
    }

    /** Ein Bild. `L`: { fast, mid, slow, at(bilderHer) }, `o`: { reduce, R }. false: nichts war neu zu zeichnen. */
    frame(now, dt, L, o) {
      const dpr = window.devicePixelRatio || 1, box = this.box;
      const R = box.R || o.R;
      const key = o.reduce ? 'r' : '';
      if (dpr !== this.dpr) {
        this.dpr = dpr;
        this.canvas.width = Math.round(box.w * dpr);
        this.canvas.height = Math.round(box.h * dpr);
        this.wake = now + 0.1;
      }
      if (key !== this.drawn || Math.abs(R - this.lastR) > 0.01) { this.drawn = key; this.lastR = R; this.wake = Math.max(this.wake, now + 0.1); }

      const target = POSES[this.mode];
      // Bewegung reduziert: nichts wandert; beim Zuhören zeigt nur die Helligkeit den Pegel.
      const moving = o.reduce ? this.mode === 'listen' : MOVING[this.mode];
      const blinking = !o.reduce && now % 4.6 < 0.32; // Lidschlag: auch in Ruhe kurz zeichnen
      if (!moving && !blinking && now > this.wake) return false;

      const P = this.pose, k = o.reduce ? 1 : 1 - Math.exp(-dt * 9);
      for (const name of KEYS) {
        let to = target[name];
        if (o.reduce && (name === 'gain' || name === 'speed' || name === 'ping' || name === 'scan')) to = 0;
        P[name] += (to - P[name]) * k;
      }
      const tones = TONES[this.tone || target.tone];
      for (let i = 0; i < 3; i++) for (let j = 0; j < 3; j++) P.rgb[i][j] += (tones[i][j] - P.rgb[i][j]) * k;
      for (const mode in POSES) P.w[mode] += ((mode === this.mode ? 1 : 0) - P.w[mode]) * k; // Anteil je Zustand
      P.now = now;
      P.still = !!o.reduce;
      P.phase += P.speed * dt;
      P.pingPos = (now % 1.6) / 1.6;
      P.scanPos = (now % 0.6) / 0.6;
      P.pulse = o.reduce ? 1 : Math.pow(Math.max(0, Math.sin(now * 4.5)), 4); // kurzer Puls etwa alle 1,4 s
      P.glow = this.mode === 'listen' ? L.fast : 0;
      P.dim = (1 - P.blink * (1 - P.pulse) * 0.5) * (1 - 0.3 * P.broken);
      // Wache: zwei kurze Blitze beim Erscheinen, danach Ruhe
      const since = now - this.flashAt;
      P.flash = !o.reduce && since < 1.3 ? Math.pow(Math.max(0, Math.sin(since / 1.3 * TAU * 2 - 0.4)), 2) * (1 - since / 1.3) : 0;
      if (since < 1.4) this.wake = Math.max(this.wake, this.flashAt + 1.5);

      const c = this.ctx, G = { cx: box.w / 2, cy: box.top + R, R, u: R / 28 };
      c.setTransform(dpr, 0, 0, dpr, 0, 0);
      c.clearRect(0, 0, box.w, box.h);
      ringwelle(c, G, P, L);
      face(c, G, P, L);
      marks(c, G, P);
      return true;
    }
  }

  window.LotseIndicator = { Indicator, POSES };
})();
