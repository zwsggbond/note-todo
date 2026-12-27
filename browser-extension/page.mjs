// Executed in the isolated world of the top document. All state lives here
// so the page can undo changes even if the extension worker disappears.
export function preparePage(id, url) {
  const root = document.scrollingElement;
  if (!root || !document.body || document.hidden || location.href !== url) {
    return { error: '网页已切换或尚未就绪。' };
  }
  globalThis.noteTodoCapture?.restore();
  const original = { left: scrollX, top: scrollY };
  const fixed = [];
  const edits = new Map();
  const events = new AbortController();
  const { signal } = events;
  let timer;

  function set(node, prop, value, priority = 'important') {
    if (!edits.has(node)) {
      edits.set(node, { before: node.getAttribute('style'), props: new Map() });
    }
    const record = edits.get(node);
    if (record.after !== undefined && record.after !== node.getAttribute('style')) record.changed = true;
    const style = node.style;
    if (!record.props.has(prop)) {
      record.props.set(prop, { value: style.getPropertyValue(prop), priority: style.getPropertyPriority(prop) });
    }
    style.setProperty(prop, value, priority);
    record.props.get(prop).applied = style.getPropertyValue(prop);
    record.props.get(prop).appliedPriority = style.getPropertyPriority(prop);
    record.after = node.getAttribute('style');
  }

  function restore() {
    if (signal.aborted) return;
    events.abort();
    clearTimeout(timer);
    delete globalThis.noteTodoCapture;
    for (const [node, record] of [...edits].reverse()) {
      if (!record.changed && node.getAttribute('style') === record.after) {
        if (record.before === null) node.removeAttribute('style');
        else node.setAttribute('style', record.before);
      } else {
        // Leave unrelated inline changes made by the site intact.
        for (const [prop, old] of record.props) {
          if (node.style.getPropertyValue(prop) === old.applied
              && node.style.getPropertyPriority(prop) === old.appliedPriority) {
            node.style.setProperty(prop, old.value, old.priority);
          }
        }
      }
    }
    window.scrollTo({ ...original, behavior: 'instant' });
  }

  function renew() {
    clearTimeout(timer);
    timer = setTimeout(restore, 9000);
  }

  function measure() {
    return {
      width: root.scrollWidth, height: root.scrollHeight,
      viewWidth: root.clientWidth, viewHeight: root.clientHeight,
      innerWidth, innerHeight, dpr: devicePixelRatio, inset: root.clientLeft,
    };
  }

  try {
    for (const name of ['pagehide', 'hashchange', 'popstate', 'resize']) {
      window.addEventListener(name, restore, { signal });
    }
    document.addEventListener('visibilitychange', () => { if (document.hidden) restore(); }, { signal });
    window.addEventListener('keydown', e => { if (e.key === 'Escape') restore(); }, { signal, capture: true });
    for (const node of new Set([document.documentElement, document.body])) {
      set(node, 'scroll-behavior', 'auto');
      set(node, 'scroll-snap-type', 'none');
      set(node, 'overflow-anchor', 'none');
    }

    // Scan once, grouping reads before writes. Sticky items keep their
    // normal flow position. Fixed bars belong to just one page edge.
    const sticky = [];
    if (root.scrollHeight > root.clientHeight || root.scrollWidth > root.clientWidth) {
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT);
      let count = 0;
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (++count > 50000 || fixed.length + sticky.length >= 512) {
          restore();
          return { error: '页面元素过多，请改用桌面滚动截图。' };
        }
        const position = getComputedStyle(node).position;
        if (position === 'sticky') sticky.push(node);
        if (position !== 'fixed') continue;
        const rect = node.getBoundingClientRect();
        if (!rect.width || !rect.height) continue;
        fixed.push({ node, right: rect.left + rect.right > innerWidth,
          bottom: rect.top + rect.bottom > innerHeight });
      }
    }
    for (const node of sticky) {
      set(node, 'transition-property', 'none');
      set(node, 'position', 'relative');
      for (const edge of ['top', 'bottom', 'left', 'right']) set(node, edge, 'auto');
    }
    for (const { node } of fixed) set(node, 'transition-property', 'none');
    const size = measure();
    const rtl = getComputedStyle(root).direction === 'rtl';
    const origin = rtl ? size.width - size.viewWidth : 0;
    let previous;

    async function step(command, tile) {
      if (signal.aborted || location.href !== url || document.hidden) {
        return { error: '已停止截图，页面或标签页已切换。' };
      }
      renew();
      if (command === 'move') {
        for (const item of fixed) {
          const show = (item.right ? tile.right : tile.x === 0)
            && (item.bottom ? tile.bottom : tile.y === 0);
          if (show === item.shown) continue;
          if (!show) set(item.node, 'opacity', '0');
          else if (item.shown === false) {
            const opacity = edits.get(item.node).props.get('opacity');
            set(item.node, 'opacity', opacity.value, opacity.priority);
          }
          item.shown = show;
        }
        window.scrollTo({ left: tile.x - origin, top: tile.y, behavior: 'instant' });
        // Wait for paint and a short lazy-load window, even on fast machines.
        await new Promise(resolve => {
          const fallback = setTimeout(resolve, 600);
          requestAnimationFrame(() => requestAnimationFrame(() => {
            clearTimeout(fallback);
            setTimeout(resolve, 100);
          }));
        });
      }
      const current = measure();
      const x = scrollX + origin, y = scrollY;
      if (signal.aborted || document.hidden || location.href !== url) {
        return { error: '已停止截图。' };
      }
      if (Object.keys(size).some(k => current[k] !== size[k]) || visualViewport?.scale !== 1) {
        return { error: '网页尺寸有变化，请等页面加载完成并保持缩放不变。' };
      }
      if (Math.abs(x - tile.x) > 1 || Math.abs(y - tile.y) > 1
          || (command === 'verify' && (x !== previous.x || y !== previous.y))) {
        return { error: '页面未能滚动到预期位置，请改用桌面滚动截图。' };
      }
      previous = { x, y };
      return { x, y, ...size };
    }

    globalThis.noteTodoCapture = { id, step, restore };
    renew();
    return size;
  } catch {
    restore();
    return { error: '网页不支持自动滚动，请尝试桌面滚动截图。' };
  }
}

export function pageStep(id, command, tile) {
  const session = globalThis.noteTodoCapture;
  if (session?.id !== id) return { error: '截图已取消或网页已切换。' };
  if (command === 'restore') {
    session.restore();
    return { restored: true };
  }
  return session.step(command, tile);
}
