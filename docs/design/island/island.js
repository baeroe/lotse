// Lotse – Insel, Entwurf. Frei schwebende Kugel, Textblase nur mit Text, Zwischentext, Antwort mit fester Höchstgröße.
// Namen und Abläufe folgen `IslandMode`/`IslandEvent` (Sources/LotseCore/Island/IslandState.swift).
(function () {
  'use strict';

  const { Indicator } = window.LotseIndicator;
  const $ = id => document.getElementById(id);
  const root = document.documentElement;

  // ───────── Maße der Insel (Punkte) ─────────
  const MAX_W = 420;            // breiteste Textblase; schmaler, wenn der Text kürzer ist
  const MAX_H = 280;            // höchste Textblase; darüber schrumpft die Schrift der Antwort
  const RADIUS = 20;            // Ecken der Blase (eine einzelne Zeile wird damit zur Pille)
  const ORB = { listening: 34, active: 24, idle: 4 }; // Radius der Kugel: 68 pt beim Zuhören, sonst 48 pt
  const ORB_TOP = 6;            // Abstand der Kugel zur Notch bzw. Menüleiste
  const SIZES = [[15, 21], [14, 20], [13, 18], [12, 17]]; // Schrift/Zeilenhöhe der Antwort, groß nach klein
  const SPRING = { response: 0.38, damping: 0.86 };       // wie SwiftUI `.spring(response:dampingFraction:)`

  const opts = {
    source: 'sim', rate: '12', interim: 'endpoint', answer: 'short',
    theme: 'auto', notch: true, reduce: matchMedia('(prefers-reduced-motion: reduce)').matches, slow: false,
  };

  // ───────── Demo-Daten (erfunden: Projekte SHOP/BILL/PORT, Person Ada, Hosts .example) ─────────
  const SAID_WORDS = [
    { w: 'Schau' }, { w: 'dir' }, { w: 'das' }, { w: 'an,', pause: 0.3 }, { w: 'das' }, { w: 'ist' }, { w: 'ein' },
    { w: 'Fehler,', alt: 'Fehl', pause: 0.3 }, { w: 'mach' }, { w: 'ein' }, { w: 'Ticket', alt: 'Tick' }, { w: 'in' },
    { w: 'SHOP', syll: 1 },
  ];
  const DAY_WORDS = [{ w: 'Was' }, { w: 'steht' }, { w: 'heute', alt: 'heut' }, { w: 'an?' }];
  const YES_WORDS = [{ w: 'Ja', syll: 1 }];
  const SAID = SAID_WORDS.map(x => x.w).join(' ');
  const DAY = DAY_WORDS.map(x => x.w).join(' ');

  const ANSWERS = {
    short: 'Erledigt: Das Ticket „Speichern schlägt fehl“ ist in SHOP angelegt.',
    long: 'Heute hast du drei Termine: um 9:30 das Standup mit dem SHOP-Team, um 11 Uhr die Abnahme der Rechnungsvorlage für BILL '
      + 'und um 15 Uhr das Gespräch mit Ada zum Portal. Im Postfach liegen zwei neue Mails: Ada schickt die freigegebene Rechnung, '
      + 'dazu kommt die Erinnerung an die Abgabe am Freitag. In SHOP sind vier Tickets offen, zwei davon dringend: „Speichern '
      + 'schlägt fehl“ und „Warenkorb leert sich nach dem Login“. In PORT wartet ein Entwurf auf deine Freigabe. Das Licht im '
      + 'Arbeitszimmer ist noch an, die Heizung steht auf 21 Grad, und der Saugroboter ist seit zehn Minuten fertig.',
  };
  ANSWERS.xlong = ANSWERS.long
    + ' Morgen geht es um 9 Uhr mit der Planung für BILL weiter, danach ist bis zum Mittag nichts eingetragen. Für Freitag steht '
    + 'die Abgabe der Rechnungsvorlage an, dafür fehlen noch die Texte für die zweite Seite und die Freigabe von Ada. Am Montag '
    + 'beginnt die neue Runde im SHOP-Team mit der Übergabe der offenen Tickets. Von den vier offenen Tickets in SHOP ist eines '
    + 'seit über einer Woche ohne Antwort, nämlich „Versandkosten falsch bei Inseln“. In PORT sind seit gestern zwei Kommentare '
    + 'zum Entwurf dazugekommen, beide zur Startseite. Die Wache „Mail von Ada“ läuft noch bis 18 Uhr und prüft alle fünf '
    + 'Minuten. Die Wache „Wasser“ erinnert dich alle zwanzig Minuten und endet um 23 Uhr.';

  const STEP_TEXT = 'Ich sehe die Fehlermeldung beim Speichern und lege dazu ein Ticket in SHOP an.';
  const CONFIRM = {
    title: 'Ticket anlegen: „Speichern schlägt fehl“ in tracker?',
    meta: 'tracker_create_item · MCP-Tool ohne Freigabe',
    args: [
      ['project_id', 'SHOP'],
      ['title', 'Speichern schlägt fehl'],
      ['description', 'Beim Speichern im Profil erscheint „Speichern fehlgeschlagen (Fehler 500)“. Erwartet: Die Änderungen werden übernommen.'],
    ],
  };

  // ───────── Sprechkurve: Silben 150–220 ms mit Wortpausen (wie `sampleEcho` in Modes.swift) ─────────
  const Speech = {
    words: [], syll: [], dur: 0, t: 0,
    load(list) {
      let seed = 7;
      const rnd = () => { seed = (seed * 1664525 + 1013904223) >>> 0; return seed / 4294967296; };
      let t = 0.25;
      this.words = []; this.syll = [];
      for (const item of list) {
        const n = item.syll || Math.max(1, (item.w.match(/[aeiouäöüy]+/gi) || []).length);
        const start = t;
        for (let i = 0; i < n; i++) {
          const len = 0.15 + rnd() * 0.07;
          this.syll.push({ start: t, len, peak: 0.55 + rnd() * 0.45 });
          t += len + 0.015;
        }
        this.words.push({ w: item.w, alt: item.alt, start, end: t });
        t += item.pause || 0.07;
      }
      this.dur = t;
    },
    restart() { this.t = 0; },
    done() { return this.t > this.dur + 0.15; },
    env(t) {
      for (const s of this.syll) {
        if (t >= s.start && t < s.start + s.len) return s.peak * Math.pow(Math.sin(Math.PI * (t - s.start) / s.len), 0.7);
      }
      return 0.015;
    },
    /** Was bis jetzt gesprochen wurde (Endtext beim Loslassen). */
    spoken() { return this.words.filter(w => w.start + 0.08 < this.t).map(w => w.w).join(' '); },
  };

  /**
   * Zwischentext zum Zeitpunkt `t` der Aufnahme: `stable` steht fest, `volatile` kann sich noch ändern.
   * endpoint: alle 0,8 s geht die ganze bisherige Aufnahme an den Server (Antwort nach 70 ms); fest ist, was in zwei Läufen
   *   hintereinander gleich war. Ein angeschnittenes Wort kommt erst falsch („Tick“) und wird im nächsten Lauf richtig.
   * apple: Worte laufend, die letzten sind vorläufig.
   * none: der Endpunkt heute, es gibt nichts bis zum Loslassen.
   */
  function interimAt(t, mode) {
    const W = Speech.words;
    if (mode === 'none') return { stable: '', volatile: '' };
    if (mode === 'apple') {
      const shown = W.filter(w => w.end + 0.12 <= t), firm = W.filter(w => w.end + 0.85 <= t);
      return { stable: firm.map(w => w.w).join(' '), volatile: shown.slice(firm.length).map(w => w.w).join(' ') };
    }
    const every = 0.8, latency = 0.07;
    const tick = Math.floor((t - latency) / every) * every;
    if (tick <= 0) return { stable: '', volatile: '' };
    const hypothesis = at => {
      const out = W.filter(w => w.end <= at).map(w => w.w);
      const cut = W.find(w => w.start + 0.1 < at && w.end > at);
      const part = cut && (cut.alt || (cut.w.length > 5 ? cut.w.slice(0, Math.ceil(cut.w.length * 0.6)) : ''));
      if (part) out.push(part);
      return out;
    };
    const now = hypothesis(tick), before = hypothesis(tick - every);
    let n = 0;
    while (n < now.length && n < before.length && now[n] === before[n]) n++;
    return { stable: now.slice(0, n).join(' '), volatile: now.slice(n).join(' ') };
  }

  // ───────── Mikrofon (optional): nur der Effektivwert, wie ihn der Audio-Tap in Swift liefert ─────────
  const Mic = {
    ready: false, stream: null, ac: null, analyser: null, buf: null,
    async on() {
      if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) throw new Error('kein Zugriff in diesem Browser');
      this.stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false } });
      this.ac = new (window.AudioContext || window.webkitAudioContext)();
      await this.ac.resume();
      this.analyser = this.ac.createAnalyser();
      this.analyser.fftSize = 4096;
      this.analyser.smoothingTimeConstant = 0;
      this.ac.createMediaStreamSource(this.stream).connect(this.analyser);
      this.buf = new Float32Array(4096);
      this.ready = true;
    },
    off() {
      if (this.stream) this.stream.getTracks().forEach(t => t.stop());
      if (this.ac) this.ac.close();
      this.ready = false; this.stream = null; this.ac = null;
    },
    /** RMS der letzten `win` Sekunden, normiert wie `EchoTrace.normalized` (RMS × 6, Sprache liegt meist unter 0,15). */
    sample(win) {
      const n = Math.min(this.buf.length, Math.max(64, Math.round(win * this.ac.sampleRate)));
      this.analyser.getFloatTimeDomainData(this.buf);
      let sum = 0;
      for (let i = this.buf.length - n; i < this.buf.length; i++) sum += this.buf[i] * this.buf[i];
      return Math.min(1, Math.sqrt(sum / n) * 6);
    },
  };

  // ───────── Pegel: ein Wert je Audiopuffer, je Bild geglättet (schnell hoch, langsam runter; wie `EchoTrace`) ─────────
  const Level = {
    raw: 0, fast: 0, mid: 0, slow: 0, kick: 0,
    _rising: false, _hist: new Float32Array(240), _head: 0, _acc: 0, _src: 0,
    at(framesAgo) { return this._hist[((this._head - framesAgo) % 240 + 240) % 240]; },
    _step() {
      const raw = this.raw;
      let onset = 0;
      if (raw > 0.22 && !this._rising) { this._rising = true; onset = Math.min(1, raw * 1.3); }
      else if (raw < 0.12) this._rising = false;
      this.fast += (raw - this.fast) * (raw > this.fast ? 0.5 : 0.12);
      this.mid += (raw - this.mid) * (raw > this.mid ? 0.22 : 0.06);
      this.slow += (raw - this.slow) * (raw > this.slow ? 0.09 : 0.03);
      this.kick = Math.min(1, this.kick + onset * 0.6) * 0.92;
      this._head = (this._head + 1) % 240;
      this._hist[this._head] = this.fast;
    },
    advance(dt) {
      // Puffer des Taps: 4096 Frames bei 48 kHz ≈ 85 ms (heute), 1024 Frames ≈ 21 ms
      const win = (opts.rate === '47' ? 1024 : 4096) / 48000;
      this._src += dt;
      while (this._src >= win) {
        this._src -= win;
        if (opts.source === 'mic' && Mic.ready) this.raw = Mic.sample(win);
        else {
          let sum = 0;
          for (let i = 0; i < 4; i++) sum += Speech.env(Speech.t - win * i / 4);
          this.raw = sum / 4;
        }
      }
      this._acc += dt;
      let n = 0;
      while (this._acc >= 1 / 60 && n < 4) { this._step(); this._acc -= 1 / 60; n++; }
      if (this._acc > 1 / 60) this._acc = 0;
    },
  };

  // ───────── Ansicht ─────────
  const el = {
    stage: $('stage'), island: $('island'), bubble: $('bubble'), content: $('content'),
    meta: $('meta'), metatext: $('metatext'), esc: $('esc'), cloud: $('cloud'), stop: $('stop'),
    transcript: $('transcript'), confirm: $('confirm'), confirmTitle: $('confirm-title'), confirmMeta: $('confirm-meta'),
    args: $('args'), status: $('status'), shot: $('shot'), answer: $('answer'), cutnote: $('cutnote'), alert: $('alert'), notice: $('notice'),
    hints: $('hints'), reply: $('reply'), readout: $('readout'), meter: $('meter'), msg: $('msg'),
    pills: $('pills'), pillrows: $('pillrows'), pillhint: $('pillhint'),
  };
  // Demo-Sitzungen in Pill-Reihenfolge (wartende zuerst, dann arbeitende, fertige, bereite).
  const SESSIONS = [
    ['claude', 'Checkout reparieren', 'waiting'], ['codex', 'Abrechnungstests', 'waiting'], ['codex', 'Rechnungsexport', 'working'],
    ['claude', 'shop api', 'working'], ['claude', 'Ticket-Sync für SHOP und BILL', 'working'], ['pi', 'portfolio', 'done'],
    ['pi', 'release notes', 'done'], ['claude', 'docs', 'idle'],
  ];
  const GLYPH = { claude: '✱', codex: '</>', pi: 'π' };
  const shortName = n => n.length <= 18 ? n : n.slice(0, 17).trimEnd() + '…';
  const ind = new Indicator($('indicator'), { w: 260, h: 140, top: 26 });
  const MODES = { idle: 'rest', listening: 'listen', recognizing: 'recognize', working: 'work', confirm: 'confirm', answer: 'rest', error: 'error', watch: 'watch' };

  let view = { kind: 'idle' };
  let hasText = false, sizeIdx = 0, cut = false, lastTextLength = 0, shownConfirm = null;

  function retrigger(node, name) { node.classList.remove(name); void node.offsetWidth; node.classList.add(name); }
  function show(node, on) {
    if (node.hidden === !on) return;
    node.hidden = !on;
    if (on) retrigger(node, 'enter');
  }
  function setText(node, text, swap) {
    if (node.textContent === text) return;
    node.textContent = text;
    if (swap) retrigger(node, 'swap');
  }
  function setParts(node, parts) {
    const stable = node.querySelector('.stable'), volatile = node.querySelector('.volatile');
    const tail = parts.volatile ? (parts.stable ? ' ' : '') + parts.volatile : '';
    if (stable.textContent !== parts.stable) stable.textContent = parts.stable;
    if (volatile.textContent !== tail) volatile.textContent = tail;
  }

  function set(next) { view = next; render(); renderPills(); }

  function render() {
    const v = view, kind = v.kind, I = el.island;
    const pending = !!v.confirm;                 // Rückfrage offen, auch während per Sprache geantwortet wird
    const hearing = kind === 'listening' || kind === 'recognizing';
    const parts = v.transcript || { stable: '', volatile: '' };
    const text = v.text || '';

    I.dataset.kind = kind;
    I.dataset.hint = kind === 'idle' && v.noQuestions ? 'amber' : '';
    I.setAttribute('aria-label', {
      idle: v.noQuestions ? 'Lotse: ohne Rückfragen' : '', listening: 'Lotse hört zu', recognizing: 'Lotse erkennt',
      working: 'Lotse arbeitet', confirm: 'Lotse fragt nach', answer: 'Lotse', error: 'Fehler', watch: 'Wache',
    }[kind]);
    ind.set(MODES[kind], pending ? 'amber' : null);

    // Die Blase gibt es nur mit Text. Ohne Text bleibt ihr letzter Inhalt stehen und blendet mit ihr aus.
    hasText = kind !== 'idle' && (!hearing || pending || !!(parts.stable || parts.volatile));
    el.bubble.classList.toggle('on', hasText);
    if (!hasText) { aim(); return; }

    // Erste Zeile: worauf sich alles bezieht (die Frage des Nutzers, der Name der Wache), rechts was dazugehört.
    const meta = kind === 'watch' ? 'Wache „' + (v.title || '') + '“' : hearing && !pending ? '' : v.question || '';
    show(el.meta, !!meta);
    setText(el.metatext, meta);
    show(el.esc, kind === 'working');
    show(el.cloud, kind === 'answer' && !!v.cloud);
    if (v.cloud) el.cloud.textContent = 'Cloud · ' + v.cloud;
    show(el.stop, kind === 'watch');

    show(el.transcript, hearing && !pending);
    setParts(el.transcript, parts);
    el.transcript.classList.toggle('over', el.transcript.firstElementChild.offsetHeight > 70);

    show(el.confirm, pending);
    if (pending && shownConfirm !== v.confirm) {
      shownConfirm = v.confirm;
      el.confirmTitle.textContent = v.confirm.title;
      el.confirmMeta.textContent = v.confirm.meta;
      el.args.replaceChildren(...v.confirm.args.flatMap(([key, value]) => {
        const dt = document.createElement('dt'), dd = document.createElement('dd');
        dt.textContent = key; dd.textContent = value;
        return [dt, dd];
      }));
    }
    show(el.hints, kind === 'confirm');
    show(el.reply, pending && hearing);
    setParts(el.reply, parts);

    // Arbeitet: bis Text des Modells läuft, steht an seiner Stelle, was Lotse gerade tut.
    show(el.status, kind === 'working' && !text);
    setText(el.status, v.status || '', true);
    // Gerade aufgenommen: Vorschau unter der Statuszeile, bis sie abläuft oder etwas Neues kommt.
    const shot = kind === 'working' && !text && !!v.shot;
    if (shot && !el.shot.firstChild) el.shot.append(document.querySelector('.stage > .window').cloneNode(true));
    show(el.shot, shot);

    const answer = kind === 'error' ? '' : text;
    if (answer.length < lastTextLength) sizeIdx = 0; // neue Antwort: wieder mit der großen Schrift beginnen
    lastTextLength = answer.length;
    show(el.answer, !!answer);
    if (el.answer.textContent !== answer) el.answer.textContent = answer;

    show(el.alert, kind === 'error');
    if (kind === 'error') el.alert.lastElementChild.textContent = text;
    show(el.notice, !!v.notice);
    if (v.notice) el.notice.lastElementChild.textContent = v.notice;

    fit();
    aim();
  }

  /** Pills: beim Zuhören ohne offene Rückfrage oder in Ruhe angetippt (`v.tapped`); höchstens sechs, dann „+N“. */
  function renderPills() {
    const v = view, list = v.sessions || [];
    const shown = list.length > 0 && ((v.kind === 'listening' && !v.confirm) || (v.kind === 'idle' && v.tapped));
    el.pills.hidden = !shown && !(v.kind === 'idle' && v.tapped && v.hint);
    el.pillhint.hidden = !(v.kind === 'idle' && v.tapped && v.hint);
    el.pillhint.textContent = v.hint || '';
    const pills = (shown ? list.slice(0, 6) : []).map(([agent, name, state]) => {
      const b = document.createElement('button');
      b.className = 'pill'; b.type = 'button'; b.dataset.state = state;
      b.title = agent + ' · ' + name;
      b.innerHTML = '<i></i><b></b><span></span>';
      b.children[1].textContent = GLYPH[agent] || '>_';
      b.children[2].textContent = shortName(name);
      b.onclick = () => { if (el.msg) el.msg.textContent = 'Springe zu ' + agent + ' · ' + name; set({ kind: 'idle' }); };
      return b;
    });
    if (shown && list.length > 6) { const m = document.createElement('span'); m.className = 'pill more'; m.textContent = '+' + (list.length - 6); pills.push(m); }
    el.pillrows.replaceChildren(...pills);
  }
  /** Größte Schrift, mit der alles in die höchste Höhe passt; während eine Antwort wächst, nie wieder größer. */
  function fit() {
    const a = el.answer;
    a.style.maxHeight = '';
    a.classList.remove('cut');
    el.cutnote.hidden = true;
    cut = false;
    if (a.hidden) return;
    const apply = i => { a.style.setProperty('--answer-size', SIZES[i][0] + 'px'); a.style.setProperty('--answer-line', SIZES[i][1] + 'px'); };
    let i = sizeIdx;
    for (; i < SIZES.length; i++) { apply(i); if (el.content.offsetHeight <= MAX_H) break; }
    if (i === SIZES.length) {
      // Kleinste Schrift reicht nicht: ganze Zeilen zeigen, das Ende ausblenden und es sagen.
      i = SIZES.length - 1;
      el.cutnote.hidden = false;
      const rest = el.content.offsetHeight - a.offsetHeight;
      a.style.maxHeight = Math.max(1, Math.floor((MAX_H - rest) / SIZES[i][1])) * SIZES[i][1] + 'px';
      a.classList.add('cut');
      cut = true;
    }
    if (i !== sizeIdx) retrigger(a, 'swap'); // Schriftwechsel bricht neu um: kurz überblenden statt springen
    sizeIdx = i;
  }

  // ───────── Form: Federn für die Kugel (Radius, Deckkraft) und die Blase (Breite, Höhe) ─────────
  const shape = {
    R: { x: ORB.idle, v: 0, to: ORB.idle }, p: { x: 0, v: 0, to: 0 },
    w: { x: 40, v: 0, to: 40 }, h: { x: 14, v: 0, to: 14 },
  };

  function aim() {
    const kind = view.kind;
    // Erkennen dauert oft nur 40 ms: die Kugel bleibt so groß wie beim Zuhören und wird erst beim Arbeiten kleiner.
    const hearing = kind === 'listening' || kind === 'recognizing';
    shape.R.to = kind === 'idle' ? ORB.idle : hearing && !view.confirm ? ORB.listening : ORB.active;
    shape.p.to = kind === 'idle' ? 0 : 1;
    if (hasText) {
      shape.w.to = Math.min(el.content.offsetWidth, MAX_W);
      shape.h.to = Math.min(el.content.offsetHeight, MAX_H);
    } else {
      shape.w.to = 40; shape.h.to = 14; // die Blase zieht sich unter die Kugel zurück, während sie ausblendet
    }
  }
  /** Oberkante der Blase: 12 pt unter dem Indikator, mit Pills darunter um deren Höhe und 10 pt tiefer. */
  function bubbleTop() {
    const bar = opts.notch ? 37 : 24, R = Math.max(ORB.idle, shape.R.x);
    const pills = !el.pills.hidden && view.kind !== 'idle' ? el.pills.offsetHeight + 10 : 0;
    return bar + ORB_TOP + 2 * R + 12 + pills;
  }
  /** Oberkante der Pills: 10 pt unter dem Indikator, angetippt 14 pt unter der Leiste. */
  function pillsTop() {
    const bar = opts.notch ? 37 : 24, R = Math.max(ORB.idle, shape.R.x);
    return view.kind === 'idle' ? bar + 14 : bar + ORB_TOP + 2 * R + 10;
  }
  function spring(s, dt) {
    if (opts.reduce) { s.x = s.to; s.v = 0; return; }
    const k = Math.pow(2 * Math.PI / SPRING.response, 2), c = 2 * SPRING.damping * Math.sqrt(k);
    let n = Math.max(1, Math.ceil(dt * 240));
    const h = dt / n;
    while (n--) { s.v += (-k * (s.x - s.to) - c * s.v) * h; s.x += s.v * h; }
    if (Math.abs(s.x - s.to) < 0.02 && Math.abs(s.v) < 0.3) { s.x = s.to; s.v = 0; }
  }

  // ───────── Abläufe ─────────
  const CANCEL = Symbol('cancel');
  let token = 0, scene = 'idle';

  function run(fn) {
    const mine = ++token;
    const ctx = {
      sleep: ms => new Promise((ok, no) => setTimeout(() => (mine === token ? ok() : no(CANCEL)), ms)),
      until: (pred, max) => new Promise((ok, no) => {
        const start = performance.now();
        const poll = () => {
          if (mine !== token) return no(CANCEL);
          if (pred() || performance.now() - start > max) return ok();
          setTimeout(poll, 30);
        };
        poll();
      }),
    };
    fn(ctx).catch(e => { if (e !== CANCEL) throw e; });
  }

  /** Text Wort für Wort: rund 45 Worte/s, das sind die gemessenen ~90 Tokens/s von qwen4 über Ollama. */
  async function stream(ctx, full, base) {
    let text = '';
    for (const part of full.match(/\S+\s*/g)) {
      text += part;
      set(Object.assign({}, base, { text }));
      await ctx.sleep(opts.slow ? 110 : 22);
    }
  }

  const question = () => (opts.answer === 'short' ? SAID : DAY);

  async function answerScene(ctx, extra) {
    const base = { kind: 'working', question: question(), status: 'Denke nach …' };
    set(Object.assign({}, base, { text: '' }));
    await ctx.sleep(extra.cloud ? 1100 : 700);
    // Cloud-Modelle liefern die Antwort in einem Stück (kein Streaming), Ollama Wort für Wort.
    if (!extra.cloud) await stream(ctx, ANSWERS[opts.answer], base);
    set({ kind: 'answer', question: question(), text: ANSWERS[opts.answer], cloud: extra.cloud || null });
  }

  const scenes = {
    async idle() { set({ kind: 'idle' }); },
    async idleNoQ() { set({ kind: 'idle', noQuestions: true }); },
    async listening() { Speech.load(SAID_WORDS); Speech.restart(); set({ kind: 'listening', loop: true }); },
    async recognizing() { set({ kind: 'recognizing', transcript: { stable: SAID, volatile: '' } }); },
    async working() { set({ kind: 'working', question: SAID, status: 'Denke nach …', text: '' }); },
    async workingText(ctx) {
      const base = { kind: 'working', question: SAID, status: 'Denke nach …' };
      set(Object.assign({}, base, { text: '' }));
      await ctx.sleep(700);
      await stream(ctx, STEP_TEXT, base);
      await ctx.sleep(1300);
      set({ kind: 'working', question: SAID, status: 'Lege das Ticket an …', text: '' });
    },
    async workingShot(ctx) {
      const base = { kind: 'working', question: SAID, status: 'Schaue auf den Bildschirm', text: '' };
      set(base);
      await ctx.sleep(400);
      set(Object.assign({}, base, { shot: true }));
      await ctx.sleep(1800);
      set(base);
    },
    async confirm() { set({ kind: 'confirm', question: SAID, confirm: CONFIRM }); },
    async answer(ctx) { await answerScene(ctx, {}); },
    async answerCloud(ctx) { await answerScene(ctx, { cloud: 'Anthropic' }); },
    async answerNotice(ctx) {
      await answerScene(ctx, {});
      await ctx.sleep(900);
      set(Object.assign({}, view, { notice: 'Vorlesen: tts.example ist nicht erreichbar.' }));
    },
    async error() { set({ kind: 'error', text: 'Spracherkennung: stt.example ist nicht erreichbar.' }); },
    async watch() { set({ kind: 'watch', title: 'Mail von Ada', text: 'Ada hat geantwortet: Die Rechnung für BILL ist freigegeben.' }); },
    async pills1() { set({ kind: 'listening', sessions: SESSIONS.slice(0, 1) }); },
    async pills3() { Speech.load(SAID_WORDS); Speech.restart(); set({ kind: 'listening', loop: true, sessions: [SESSIONS[0], SESSIONS[2], SESSIONS[5]] }); },
    async pills8() { set({ kind: 'listening', sessions: SESSIONS }); },
    async pillsTap(ctx) {
      set({ kind: 'idle', tapped: true, sessions: [SESSIONS[0], SESSIONS[2], SESSIONS[5]] });
      await ctx.sleep(3000);
      set({ kind: 'idle' });
    },
    async pillsHint() { set({ kind: 'idle', tapped: true, sessions: SESSIONS.slice(0, 1), hint: 'Halte ⌥ rechts, um deine Agenten zu sehen. Klick auf eine Pill springt hin.' }); },
  };

  function go(name) {
    scene = name;
    markScene();
    run(scenes[name]);
  }

  /** Ganzer Zug: zuhören → erkennen → arbeiten → Rückfrage → „ja“ → Antwort → Ruhe. */
  async function fullFlow(ctx) {
    set({ kind: 'idle' });
    await ctx.sleep(600);
    Speech.load(SAID_WORDS); Speech.restart();
    set({ kind: 'listening' });
    await ctx.until(() => Speech.done(), opts.source === 'mic' ? 7000 : 9000);
    await ctx.sleep(250);
    set({ kind: 'recognizing', transcript: { stable: SAID, volatile: '' } });
    await ctx.sleep(350); // Parakeet antwortet warm nach rund 40 ms; hier länger, damit man den Zustand sieht
    const base = { kind: 'working', question: SAID, status: 'Denke nach …' };
    set(Object.assign({}, base, { text: '' }));
    await ctx.sleep(900);
    set(Object.assign({}, base, { status: 'Schaue auf den Bildschirm', text: '' }));
    await ctx.sleep(500);
    set(Object.assign({}, base, { status: 'Schaue auf den Bildschirm', text: '', shot: true }));
    await ctx.sleep(1300);
    await stream(ctx, STEP_TEXT, base);
    await ctx.sleep(800);
    set({ kind: 'confirm', question: SAID, confirm: CONFIRM });
    await ctx.sleep(3200);
    Speech.load(YES_WORDS); Speech.restart();
    set({ kind: 'listening', question: SAID, confirm: CONFIRM });
    await ctx.until(() => Speech.t > 1.7, 3000);
    set({ kind: 'recognizing', question: SAID, confirm: CONFIRM, transcript: { stable: 'Ja', volatile: '' } });
    await ctx.sleep(300);
    await finishTicket(ctx);
  }

  async function finishTicket(ctx) {
    const base = { kind: 'working', question: SAID, status: 'Lege das Ticket an …' };
    set(Object.assign({}, base, { text: '' }));
    await ctx.sleep(1300);
    await stream(ctx, ANSWERS.short, base);
    set({ kind: 'answer', question: SAID, text: ANSWERS.short });
    await ctx.sleep(5500);
    set({ kind: 'idle' });
  }

  // Sprechtaste: halten = zuhören, loslassen = der Zug läuft weiter.
  let held = false;
  function pttDown() {
    if (held) return;
    held = true;
    $('ptt').classList.add('held');
    scene = ''; markScene();
    token++; // laufenden Ablauf abbrechen, wie die Sprechtaste einen Zug abbricht
    if (view.kind === 'confirm') {
      Speech.load(YES_WORDS); Speech.restart();
      set({ kind: 'listening', question: view.question, confirm: view.confirm });
    } else {
      Speech.load(opts.answer === 'short' ? SAID_WORDS : DAY_WORDS); Speech.restart();
      set({ kind: 'listening' });
    }
  }
  function pttUp() {
    if (!held) return;
    held = false;
    $('ptt').classList.remove('held');
    if (view.kind !== 'listening') return;
    const said = Speech.spoken();
    if (view.confirm) {
      const pending = view;
      run(async ctx => {
        if (!said) { set({ kind: 'confirm', question: pending.question, confirm: pending.confirm }); return; }
        set(Object.assign({}, pending, { kind: 'recognizing', transcript: { stable: said, volatile: '' } }));
        await ctx.sleep(250);
        await finishTicket(ctx);
      });
      return;
    }
    run(async ctx => {
      if (!said) { set({ kind: 'idle' }); return; } // nichts gesagt: die Insel schließt
      set({ kind: 'recognizing', transcript: { stable: said, volatile: '' } });
      await ctx.sleep(250);
      const base = { kind: 'working', question: said, status: 'Denke nach …' };
      set(Object.assign({}, base, { text: '' }));
      await ctx.sleep(800);
      await stream(ctx, ANSWERS[opts.answer], base);
      set({ kind: 'answer', question: said, text: ANSWERS[opts.answer] });
      await ctx.sleep(Math.min(30, 4 + 0.06 * ANSWERS[opts.answer].length) * 1000); // `IslandState.readingTime`
      set({ kind: 'idle' });
    });
  }

  // ───────── Werkzeugleiste ─────────
  function markScene() {
    for (const b of $('states').children) b.setAttribute('aria-pressed', String(b.dataset.scene === scene));
  }
  function markOptions() {
    for (const seg of document.querySelectorAll('.seg[data-opt]')) {
      for (const b of seg.children) b.setAttribute('aria-pressed', String(b.dataset.val === String(opts[seg.dataset.opt])));
    }
    for (const box of document.querySelectorAll('input[data-opt]')) box.checked = !!opts[box.dataset.opt];
  }
  const dark = matchMedia('(prefers-color-scheme: dark)');
  function applyOptions() {
    root.dataset.theme = opts.theme === 'auto' ? (dark.matches ? 'dark' : 'light') : opts.theme;
    root.dataset.reduce = opts.reduce ? '1' : '0';
    el.stage.dataset.notch = opts.notch ? '1' : '0';
    markOptions();
    aim();
  }
  dark.addEventListener('change', applyOptions);

  async function choose(name, value) {
    opts[name] = value;
    if (name === 'source') {
      el.msg.textContent = '';
      if (value === 'mic') {
        try { await Mic.on(); } catch (e) {
          opts.source = 'sim';
          el.msg.textContent = 'Mikrofon nicht verfügbar (' + (e && e.message ? e.message : e) + '). Über file:// erlauben es nicht alle Browser: '
            + 'im Ordner „python3 -m http.server 8000“ starten und http://localhost:8000 öffnen.';
        }
      } else Mic.off();
    }
    applyOptions();
    if (name === 'answer' && /^answer/.test(scene)) go(scene);
  }

  document.querySelectorAll('.seg[data-opt]').forEach(seg => seg.addEventListener('click', e => {
    const b = e.target.closest('button');
    if (b) choose(seg.dataset.opt, b.dataset.val);
  }));
  document.querySelectorAll('input[data-opt]').forEach(box => box.addEventListener('change', () => choose(box.dataset.opt, box.checked)));
  $('states').addEventListener('click', e => { const b = e.target.closest('button'); if (b) go(b.dataset.scene); });
  $('play').addEventListener('click', () => { scene = ''; markScene(); run(fullFlow); });
  el.stop.addEventListener('click', () => go('idle')); // „Stopp“ beendet die Wache, die Meldung schließt

  const ptt = $('ptt');
  ptt.addEventListener('pointerdown', e => { ptt.setPointerCapture(e.pointerId); pttDown(); });
  ptt.addEventListener('pointerup', pttUp);
  ptt.addEventListener('pointercancel', pttUp);
  addEventListener('keydown', e => {
    if (e.code === 'AltRight') { e.preventDefault(); if (!e.repeat) pttDown(); }
    else if (e.code === 'Escape') go('idle');
  });
  addEventListener('keyup', e => { if (e.code === 'AltRight') pttUp(); });
  addEventListener('blur', pttUp);

  // Indikator in allen Zuständen: 48 pt (wie in der Insel) und 28 pt, frei auf dem Seitenhintergrund
  const strip = [];
  for (const [mode, caption] of [['listen', 'Hört zu'], ['recognize', 'Erkennt'], ['work', 'Arbeitet'], ['confirm', 'Rückfrage'], ['rest', 'Antwort'], ['error', 'Fehler'], ['watch', 'Wache']]) {
    const figure = document.createElement('figure'), pair = document.createElement('div');
    pair.className = 'pair';
    for (const box of [{ w: 104, h: 92, top: 22, R: 24 }, { w: 64, h: 56, top: 14, R: 14 }]) {
      const canvas = document.createElement('canvas');
      canvas.style.cssText = `width:${box.w}px;height:${box.h}px`;
      pair.appendChild(canvas);
      const one = new Indicator(canvas, box);
      one.set(mode);
      strip.push(one);
    }
    const text = document.createElement('figcaption');
    text.textContent = caption;
    figure.append(pair, text);
    $('strip').appendChild(figure);
  }

  // ───────── Bild für Bild ─────────
  let last = performance.now(), readout = '';
  function frame(ms) {
    const now = ms / 1000, dt = Math.min(0.05, Math.max(0, (ms - last) / 1000));
    last = ms;

    // Uhr der Aufnahme. Simuliert läuft sie durch; mit Mikrofon rückt der Demo-Text nur vor, solange gesprochen wird.
    const listening = view.kind === 'listening';
    const mic = opts.source === 'mic' && Mic.ready;
    if (!mic || !listening || Level.fast > 0.12 || Speech.done()) Speech.t += dt;
    if (Speech.t > Speech.dur + 1.4 && (!listening || view.loop)) Speech.restart();
    Level.advance(dt);

    if (listening) {
      const parts = interimAt(Speech.t, opts.interim);
      const old = view.transcript;
      if (!old || old.stable !== parts.stable || old.volatile !== parts.volatile) { view.transcript = parts; render(); }
    }

    for (const s of [shape.R, shape.p, shape.w, shape.h]) spring(s, dt);
    const st = el.island.style;
    st.setProperty('--p', Math.max(0, Math.min(1, shape.p.x)).toFixed(3));
    st.setProperty('--w', Math.max(0, shape.w.x).toFixed(2));
    st.setProperty('--h', Math.max(0, shape.h.x).toFixed(2));
    st.setProperty('--r', Math.max(0, Math.min(RADIUS, shape.h.x / 2)).toFixed(2));
    st.setProperty('--top', bubbleTop().toFixed(2));
    st.setProperty('--pills-top', pillsTop().toFixed(2));

    opts.R = Math.max(ORB.idle, shape.R.x);
    ind.frame(now, dt, Level, opts);
    for (const one of strip) one.frame(now, dt, Level, opts);

    const info = view.kind === 'idle' ? 'Ruhe: Punkt, 8 pt'
      : `Indikator ${Math.round(shape.R.x * 2)} pt · ` + (hasText
        ? `Blase ${Math.round(shape.w.x)} × ${Math.round(shape.h.x)} pt` + (el.answer.hidden ? '' : ` · Antwort ${SIZES[sizeIdx][0]} pt` + (cut ? ', gekürzt' : ''))
        : 'keine Blase');
    if (info !== readout) { readout = info; el.readout.textContent = info; }
    el.meter.style.transform = `scaleX(${Level.fast.toFixed(3)})`;

    requestAnimationFrame(frame);
  }

  // Start. Zustand und Schalter lassen sich über die Adresse setzen, z. B. index.html#scene=answer&theme=light&answer=long
  const params = new URLSearchParams(location.hash.slice(1));
  for (const [key, value] of params) {
    if (key in opts && key !== 'R') opts[key] = typeof opts[key] === 'boolean' ? value === '1' : value;
  }
  if (opts.source === 'mic') opts.source = 'sim'; // das Mikrofon braucht einen Klick
  Speech.load(SAID_WORDS);
  applyOptions();
  go(params.get('scene') in scenes ? params.get('scene') : 'idle');
  if (params.get('scene') === 'flow') { scene = ''; markScene(); run(fullFlow); }
  requestAnimationFrame(frame);
})();
