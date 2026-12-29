// The drawing stage of a written page. A page has named parts (the nodes and arrows of a diagram, the
// items of a whiteboard, or elements marked data-draw). Aura hides the parts a scene will draw, then
// draws them stroke by stroke while the narrator speaks, and traces flows along arrows.
(() => {
  if (window.aura) return;
  const WIDTH = 1440, HEIGHT = 810;
  const SVG = 'http://www.w3.org/2000/svg';
  const SHAPES = 'path,line,rect,circle,ellipse,polygon,polyline';
  const parts = new Map(); // name -> elements
  const problems = [];
  let built = Promise.resolve();

  const add = (name, ...elements) => {
    const found = elements.filter(Boolean);
    if (found.length) parts.set(name, [...(parts.get(name) ?? []), ...found]);
  };

  const THEMES = {
    dark: { background: '#0f1020', ink: '#f4f5ff', line: '#aab2ff', fill: '#20244d', group: '#171a36', accent: '#7ee0b5' },
    light: { background: '#fbfbff', ink: '#1b1d2e', line: '#4b50a8', fill: '#e8eaff', group: '#f1f2fb', accent: '#0f9d6c' },
  };
  const fontOf = style => style === 'clean' ? 'system-ui, sans-serif' : '"Chalkboard SE", "Comic Neue", "Marker Felt", cursive';

  function canvas({ theme, style, title }) {
    const colors = THEMES[theme] ?? THEMES.dark;
    document.documentElement.style.background = colors.background;
    document.body.style.cssText = `margin:0;width:${WIDTH}px;height:${HEIGHT}px;overflow:hidden;background:${colors.background};color:${colors.ink};font-family:${fontOf(style)}`;
    if (title) {
      const heading = document.createElement('div');
      heading.textContent = title;
      heading.style.cssText = 'position:absolute;left:0;right:0;top:22px;text-align:center;font-size:36px;font-weight:700';
      document.body.append(heading);
    }
    return { colors, top: title ? 90 : 30 };
  }

  const definition = () => JSON.parse(document.getElementById('aura-definition').textContent);

  async function renderDiagram() {
    const { source, style, theme, title } = definition();
    const { colors, top } = canvas({ theme, style, title });
    window.mermaid.initialize({
      startOnLoad: false, securityLevel: 'strict', look: style === 'clean' ? 'classic' : 'handDrawn', handDrawnSeed: 7,
      // Labels as SVG text: HTML labels inside a scaled drawing are measured and painted differently at a
      // take's fractional scale, which cuts the ends off words.
      theme: 'base', fontFamily: fontOf(style), htmlLabels: false,
      themeVariables: {
        fontSize: '24px', background: colors.background, primaryColor: colors.fill, primaryTextColor: colors.ink,
        primaryBorderColor: colors.line, lineColor: colors.line, textColor: colors.ink, clusterBkg: colors.group,
        clusterBorder: colors.line, edgeLabelBackground: colors.background, actorBkg: colors.fill,
        actorTextColor: colors.ink, actorBorder: colors.line, actorLineColor: colors.line, signalColor: colors.line,
        signalTextColor: colors.ink, noteBkgColor: colors.group, noteTextColor: colors.ink, noteBorderColor: colors.accent,
      },
      flowchart: { useMaxWidth: false, padding: 18, nodeSpacing: 60, rankSpacing: 80, wrappingWidth: 600 },
      sequence: { useMaxWidth: false, mirrorActors: false, messageMargin: 48 },
    });
    const holder = document.createElement('div');
    holder.style.cssText = `position:absolute;left:40px;right:40px;top:${top}px;bottom:30px;display:flex;align-items:center;justify-content:center`;
    document.body.append(holder);
    const { svg } = await window.mermaid.render('d', source);
    holder.innerHTML = svg;
    const drawing = holder.querySelector('svg');
    const box = drawing.viewBox.baseVal;
    // As large as fits, but a small diagram is not blown up past twice its size.
    const scale = Math.min(holder.clientWidth / box.width, holder.clientHeight / box.height, 2);
    drawing.setAttribute('width', box.width * scale);
    drawing.setAttribute('height', box.height * scale);
    drawing.style.maxWidth = 'none';
    if (scale < 0.7) problems.push(`The diagram is shrunk to ${Math.round(scale * 100)}% to fit, so its text will be small. Make it simpler or change its direction.`);
    nameDiagramParts(drawing);
  }

  function nameDiagramParts(drawing) {
    const nodes = new Set();
    for (const node of drawing.querySelectorAll('g.node, g[id*="-flowchart-"]')) {
      const name = node.id.match(/flowchart-(.+)-\d+$/)?.[1];
      if (name) { nodes.add(name); add(name, node); }
    }
    for (const group of drawing.querySelectorAll('g.cluster')) {
      const name = group.id.replace(/^d-/, '');
      nodes.add(name); add(name, group);
    }
    const seen = new Map();
    for (const edge of drawing.querySelectorAll('[data-et="edge"]')) {
      const id = edge.getAttribute('data-id') ?? '';
      // L_from_to_n, where the names themselves may hold underscores.
      const words = id.replace(/^L_/, '').replace(/_\d+$/, '').split('_');
      let name = id;
      for (let i = 1; i < words.length; i++) {
        const from = words.slice(0, i).join('_'), to = words.slice(i).join('_');
        if (nodes.has(from) && nodes.has(to)) { name = `${from}->${to}`; break; }
      }
      const count = (seen.get(name) ?? 0) + 1;
      seen.set(name, count);
      const label = drawing.querySelector(`g.label[data-id="${CSS.escape(id)}"]`)?.closest('g.edgeLabel');
      edge.dataset.auraArrow = '';
      add(count > 1 ? `${name}#${count}` : name, edge, label);
    }
    for (const element of drawing.querySelectorAll('[data-et="participant"], [data-et="life-line"]')) {
      add(element.getAttribute('data-id'), element.closest('g[id^="root-"]') ?? element);
    }
    drawing.querySelectorAll('[data-et="message"]').forEach((line, index) => {
      const text = line.previousElementSibling;
      line.dataset.auraArrow = '';
      add(`m${index + 1}`, text?.classList.contains('messageText') ? text : null, line);
    });
    drawing.querySelectorAll('[data-et="note"]').forEach((note, index) => add(`n${index + 1}`, note));
    // Anything mermaid draws that has no name of its own can still be revealed as a whole.
    if (!parts.size) add('diagram', drawing.querySelector('g'));
  }

  // MARK: whiteboard

  const make = (tag, attributes = {}, parent) => {
    const element = document.createElementNS(SVG, tag);
    for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value);
    parent?.append(element);
    return element;
  };
  const BOXED = new Set(['box', 'ellipse', 'diamond', 'cylinder']);
  const sizeOf = item => ({ x: item.x, y: item.y, width: item.width ?? 200, height: item.height ?? 100 });
  const centre = item => { const b = sizeOf(item); return { x: b.x + b.width / 2, y: b.y + b.height / 2 }; };

  // Where the line from a shape's centre towards `target` leaves the shape.
  function edgeOf(item, target) {
    const b = sizeOf(item), c = centre(item), dx = target.x - c.x, dy = target.y - c.y;
    if (!dx && !dy) return c;
    const t = item.kind === 'ellipse' ? 1 / Math.hypot(dx / (b.width / 2), dy / (b.height / 2))
      : item.kind === 'diamond' ? 1 / (Math.abs(dx) / (b.width / 2) + Math.abs(dy) / (b.height / 2))
        : Math.min(dx ? b.width / 2 / Math.abs(dx) : Infinity, dy ? b.height / 2 / Math.abs(dy) : Infinity);
    const gap = 8 / Math.hypot(dx, dy);
    return { x: c.x + dx * (t + gap), y: c.y + dy * (t + gap) };
  }

  function write(group, text, x, y, width, size, colour, anchor = 'middle') {
    const element = make('text', { x, y, fill: colour, 'font-size': size, 'text-anchor': anchor }, group);
    const lines = [];
    for (const paragraph of String(text).split('\n')) {
      let line = '';
      for (const word of paragraph.split(/\s+/)) {
        element.textContent = line ? `${line} ${word}` : word;
        if (line && element.getComputedTextLength() > width) { lines.push(line); line = word; }
        else line = element.textContent;
      }
      lines.push(line);
    }
    element.textContent = '';
    let widest = 0;
    lines.forEach((line, index) => {
      const span = make('tspan', { x, dy: index ? size * 1.25 : 0 }, element);
      span.textContent = line;
      widest = Math.max(widest, span.getComputedTextLength());
    });
    element.setAttribute('y', y - (lines.length - 1) * size * 0.625);
    element.setAttribute('dominant-baseline', 'middle');
    return { element, width: widest, height: lines.length * size * 1.25 };
  }

  async function renderBoard() {
    const { items, style, theme, title } = definition();
    const { colors } = canvas({ theme, style, title });
    await document.fonts.ready;
    const svg = make('svg', { width: WIDTH, height: HEIGHT, viewBox: `0 0 ${WIDTH} ${HEIGHT}`, style: 'position:absolute;inset:0' });
    document.body.append(svg);
    const rc = window.rough.svg(svg);
    const byID = new Map();
    for (const item of items) {
      if (byID.has(item.id)) problems.push(`Two items are called ${item.id}.`);
      byID.set(item.id, item);
    }
    const sketch = seed => ({ roughness: style === 'clean' ? 0 : 1.4, bowing: style === 'clean' ? 0 : 1.2, strokeWidth: 2.5,
      disableMultiStroke: style === 'clean', seed });

    for (const [index, item] of items.entries()) {
      const group = make('g', {}, svg), colour = item.color ?? colors.line, seed = index + 11;
      const options = { ...sketch(seed), stroke: colour, ...(item.fill ? { fill: item.fill, fillStyle: 'hachure', hachureGap: 9, fillWeight: 1 } : {}),
        ...(item.dashed ? { strokeLineDash: [10, 9] } : {}) };
      if (BOXED.has(item.kind)) {
        const { x, y, width, height } = sizeOf(item);
        if (x < 0 || y < 0 || x + width > WIDTH || y + height > HEIGHT) problems.push(`${item.id} runs off the 1440×810 board.`);
        if (item.kind === 'box') group.append(rc.rectangle(x, y, width, height, options));
        if (item.kind === 'ellipse') group.append(rc.ellipse(x + width / 2, y + height / 2, width, height, options));
        if (item.kind === 'diamond') group.append(rc.polygon([[x + width / 2, y], [x + width, y + height / 2], [x + width / 2, y + height], [x, y + height / 2]], options));
        if (item.kind === 'cylinder') {
          const lid = Math.min(18, height / 5);
          group.append(rc.ellipse(x + width / 2, y + lid, width, lid * 2, options));
          group.append(rc.path(`M ${x} ${y + lid} L ${x} ${y + height - lid} A ${width / 2} ${lid} 0 0 0 ${x + width} ${y + height - lid} L ${x + width} ${y + lid}`, options));
        }
        // A shape holding others is a container: its name goes at the top, out of their way.
        const holds = items.some(other => other !== item && BOXED.has(other.kind) && contains(item, other));
        if (item.label) {
          const size = item.size ?? 24;
          const label = write(group, item.label, x + width / 2, holds ? y + size : y + height / 2 + (item.kind === 'cylinder' ? 8 : 0), width - 16, size, colors.ink);
          if (label.width > width - 8 || label.height > height) problems.push(`The label of ${item.id} does not fit; make it bigger or the words shorter.`);
        }
      } else if (item.kind === 'text') {
        const size = item.size ?? 28;
        const label = write(group, item.label ?? '', item.x, item.y, item.width ?? 600, size, item.color ?? colors.ink, 'middle');
        if (item.x - label.width / 2 < 0 || item.x + label.width / 2 > WIDTH || item.y < 0 || item.y > HEIGHT) problems.push(`${item.id} runs off the board.`);
      } else if (item.kind === 'arrow' || item.kind === 'line') {
        let points = item.points?.map(([x, y]) => ({ x, y }));
        if (item.from !== undefined || item.to !== undefined) {
          const from = byID.get(item.from), to = byID.get(item.to);
          if (!from || !to) { problems.push(`${item.id} joins ${item.from} to ${item.to}, and one of them is not on the board.`); group.remove(); continue; }
          const via = points ?? [];
          points = [edgeOf(from, via[0] ?? centre(to)), ...via, edgeOf(to, via.at(-1) ?? centre(from))];
        }
        if (!points || points.length < 2) { problems.push(`${item.id} needs from and to, or two or more points.`); group.remove(); continue; }
        group.dataset.auraArrow = '';
        group.append(rc.linearPath(points.map(p => [p.x, p.y]), options));
        if (item.kind === 'arrow') {
          const end = points.at(-1), before = points.at(-2), angle = Math.atan2(end.y - before.y, end.x - before.x);
          for (const side of [-0.45, 0.45]) {
            group.append(rc.line(end.x - 17 * Math.cos(angle + side), end.y - 17 * Math.sin(angle + side), end.x, end.y, { ...sketch(seed), stroke: colour }));
          }
        }
        if (item.label) {
          const middle = Math.floor((points.length - 1) / 2), a = points[middle], b = points[middle + 1];
          const x = (a.x + b.x) / 2, y = (a.y + b.y) / 2, size = item.size ?? 20;
          const backing = make('rect', { fill: colors.background }, group);
          const label = write(group, item.label, x, y, 220, size, colors.ink);
          for (const [key, value] of Object.entries({ x: x - label.width / 2 - 6, y: y - label.height / 2, width: label.width + 12, height: label.height })) {
            backing.setAttribute(key, value);
          }
          backing.dataset.backing = 'true';
        }
      } else problems.push(`${item.id}: there is no item of kind ${item.kind}.`);
      add(item.id, group);
    }
    const shapes = items.filter(item => BOXED.has(item.kind));
    for (const [i, a] of shapes.entries()) {
      for (const b of shapes.slice(i + 1)) {
        const p = sizeOf(a), q = sizeOf(b);
        const apart = p.x + p.width <= q.x || q.x + q.width <= p.x || p.y + p.height <= q.y || q.y + q.height <= p.y;
        if (!apart && !contains(a, b) && !contains(b, a)) problems.push(`${a.id} and ${b.id} overlap.`);
      }
    }
  }

  function contains(outer, inner) {
    const p = sizeOf(outer), q = sizeOf(inner);
    return q.x >= p.x && q.y >= p.y && q.x + q.width <= p.x + p.width && q.y + q.height <= p.y + p.height;
  }

  // MARK: drawing

  const elementsOf = name => parts.get(name) ?? [...document.querySelectorAll(`[data-draw="${CSS.escape(name)}"]`)];
  const names = () => [...new Set([...parts.keys(), ...[...document.querySelectorAll('[data-draw]')].map(e => e.dataset.draw)])];

  function union(elements) {
    const boxes = elements.map(e => e.getBoundingClientRect()).filter(b => b.width || b.height);
    if (!boxes.length) return { x: 0, y: 0, width: 0, height: 0 };
    const x = Math.min(...boxes.map(b => b.left)), y = Math.min(...boxes.map(b => b.top));
    return { x, y, width: Math.max(...boxes.map(b => b.right)) - x, height: Math.max(...boxes.map(b => b.bottom)) - y };
  }

  const frames = (seconds, step) => new Promise(resolve => {
    if (!seconds) { step(1); resolve(); return; }
    const began = performance.now();
    const tick = now => {
      const t = Math.min(1, Math.max(0, (now - began) / (seconds * 1000)));
      step(t);
      if (t < 1) requestAnimationFrame(tick); else resolve();
    };
    requestAnimationFrame(tick);
  });

  const dot = colour => {
    const element = document.createElement('div');
    element.style.cssText = `position:fixed;left:0;top:0;width:16px;height:16px;margin:-8px;border-radius:50%;background:${colour};box-shadow:0 0 18px 6px ${colour};pointer-events:none;z-index:999;display:none`;
    document.body.append(element);
    return element;
  };
  const moveTo = (pen, path, length) => {
    const matrix = path.getScreenCTM();
    if (!matrix) return;
    const point = path.getPointAtLength(length).matrixTransform(matrix);
    pen.style.display = 'block';
    pen.style.transform = `translate(${point.x}px, ${point.y}px)`;
  };
  const lengthOf = shape => { try { return shape.getTotalLength(); } catch { return 0; } };

  // Strokes are drawn one after another, with a pen at the tip; words and fills arrive behind it.
  async function drawPart(elements, seconds) {
    const strokes = [], fading = [];
    for (const element of elements) {
      element.style.visibility = '';
      if (!(element instanceof SVGElement)) { fading.push(element); continue; }
      const shapes = [...element.matches(SHAPES) ? [element] : [], ...element.querySelectorAll(SHAPES)];
      for (const shape of shapes) {
        const style = getComputedStyle(shape), length = lengthOf(shape);
        if (shape.dataset.backing || style.stroke === 'none' || !length || style.strokeDasharray !== 'none') fading.push(shape);
        else strokes.push({ shape, length, saved: shape.getAttribute('style'), marker: style.markerEnd });
      }
      fading.push(...element.matches('text,foreignObject') ? [element] : [], ...element.querySelectorAll('text,foreignObject'));
    }
    const total = strokes.reduce((sum, s) => sum + s.length, 0);
    const pen = dot((THEMES[document.body.style.background.includes('251') ? 'light' : 'dark']).accent);
    for (const stroke of strokes) {
      Object.assign(stroke.shape.style, { strokeDasharray: `${stroke.length}`, strokeDashoffset: `${stroke.length}`, fillOpacity: '0', markerEnd: 'none' });
    }
    await frames(seconds, t => {
      // With nothing to stroke, fade through the whole time; otherwise words follow the pen.
      const words = total ? Math.min(1, Math.max(0, (t - 0.45) / 0.55)) : t;
      for (const element of fading) element.style.opacity = words;
      let travelled = total * Math.min(1, t / 0.85);
      for (const stroke of strokes) {
        const along = Math.min(stroke.length, Math.max(0, travelled));
        stroke.shape.style.strokeDashoffset = `${stroke.length - along}`;
        if (travelled > 0 && travelled < stroke.length) moveTo(pen, stroke.shape, along);
        travelled -= stroke.length;
      }
    });
    pen.remove();
    for (const stroke of strokes) {
      if (stroke.saved === null) stroke.shape.removeAttribute('style'); else stroke.shape.setAttribute('style', stroke.saved);
    }
    for (const element of fading) element.style.opacity = '';
  }

  // A dot runs along an arrow; anything else swells and glows.
  async function tracePart(elements, seconds) {
    const colour = (THEMES[document.body.style.background.includes('251') ? 'light' : 'dark']).accent;
    const paths = elements.filter(e => e.dataset.auraArrow !== undefined)
      .flatMap(e => [...e.matches('path,line') ? [e] : [], ...e.querySelectorAll('path,line')])
      .filter(path => lengthOf(path) && getComputedStyle(path).stroke !== 'none');
    if (paths.length) {
      const path = paths.reduce((a, b) => lengthOf(b) > lengthOf(a) ? b : a), length = lengthOf(path), pen = dot(colour);
      await frames(seconds, t => moveTo(pen, path, length * t));
      pen.remove();
    } else {
      await frames(seconds, t => {
        const glow = Math.sin(Math.PI * t);
        for (const element of elements) element.style.filter = t < 1 ? `drop-shadow(0 0 ${glow * 22}px ${colour})` : '';
      });
    }
  }

  async function each(ids, seconds, action) {
    await built;
    if (ids.some(id => !elementsOf(id).length)) return null;
    for (const id of ids) await action(elementsOf(id), seconds / ids.length);
    return union(ids.flatMap(elementsOf));
  }

  window.aura = {
    get ready() { return built.then(() => true); },
    async describe() {
      await built;
      return { ids: names(), problems };
    },
    // Hides what this scene will draw, and what it has not been told to show. False when a name is unknown.
    async stage(shown, drawn) {
      await built;
      if ([...shown, ...drawn].some(name => !elementsOf(name).length)) return false;
      for (const name of names()) {
        if (!shown.includes(name)) for (const element of elementsOf(name)) element.style.visibility = 'hidden';
      }
      return true;
    },
    draw: (ids, seconds) => each(ids, seconds, drawPart),
    trace: (ids, seconds) => each(ids, seconds, tracePart),
  };

  const build = render => {
    built = new Promise(resolve => window.addEventListener('DOMContentLoaded', resolve, { once: true }))
      .then(render)
      .catch(error => { problems.push(`The drawing could not be made: ${String(error?.message ?? error).slice(0, 400)}`); });
  };
  window.AuraStage = { diagram: () => build(renderDiagram), board: () => build(renderBoard) };
})();
