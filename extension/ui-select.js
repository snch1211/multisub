// MultiSub — custom dropdown (select-only combobox, WAI-ARIA APG pattern).
//
// MSSelect.enhance(selectEl) keeps the native <select> as the single source of
// truth (value, options, change events) but hides it and draws its own
// button + listbox, so the control looks the same on macOS, Windows and Linux.
// Code that sets `select.value`, `select.selectedIndex`, `disabled` or
// replaces the <option>s keeps working: the widget follows along.
//
// Keyboard: ↓/↑/Enter/Space/Alt+↓ open; while open ↓/↑ move, Home/End jump,
// Enter/Space pick, Esc closes without changing, Tab picks and moves on;
// typing letters jumps to the matching option.
'use strict';

(function () {
  if (globalThis.MSSelect) return;
  const SPRITE = 'lucide-sprite.svg';
  const SVG_NS = 'http://www.w3.org/2000/svg';
  let seq = 0;
  const widgets = new WeakMap();

  function chevron() {
    const svg = document.createElementNS(SVG_NS, 'svg');
    svg.setAttribute('class', 'icon ms-select-chevron');
    svg.setAttribute('aria-hidden', 'true');
    const use = document.createElementNS(SVG_NS, 'use');
    use.setAttribute('href', SPRITE + '#chevron-down');
    svg.appendChild(use);
    return svg;
  }

  function enhance(select) {
    if (!select || widgets.has(select)) return widgets.get(select);
    const id = select.id || ('ms-select-' + (++seq));
    if (!select.id) select.id = id;

    const wrap = document.createElement('div');
    wrap.className = 'ms-select';
    const combo = document.createElement('div');
    combo.className = 'ms-select-button';
    combo.id = id + '-combo';
    combo.tabIndex = 0;
    combo.setAttribute('role', 'combobox');
    combo.setAttribute('aria-haspopup', 'listbox');
    combo.setAttribute('aria-expanded', 'false');
    const valueEl = document.createElement('span');
    valueEl.className = 'ms-select-value';
    combo.appendChild(valueEl);
    combo.appendChild(chevron());

    const list = document.createElement('ul');
    list.className = 'ms-select-list';
    list.id = id + '-listbox';
    list.setAttribute('role', 'listbox');
    list.tabIndex = -1;
    list.hidden = true;
    combo.setAttribute('aria-controls', list.id);

    wrap.appendChild(combo);
    wrap.appendChild(list);
    select.insertAdjacentElement('afterend', wrap);
    select.classList.add('ms-native');
    select.tabIndex = -1;
    select.setAttribute('aria-hidden', 'true');

    // Labels pointing at the <select> now name the combobox.
    const labels = Array.from(document.querySelectorAll('label[for="' + CSS.escape(id) + '"]'));
    if (labels.length) {
      labels.forEach((l, i) => {
        if (!l.id) l.id = id + '-label' + (i || '');
        l.htmlFor = combo.id;
      });
      combo.setAttribute('aria-labelledby', labels.map((l) => l.id).join(' '));
    } else if (select.getAttribute('aria-label')) {
      combo.setAttribute('aria-label', select.getAttribute('aria-label'));
    } else if (select.closest('label')) {
      const lab = select.closest('label');
      const span = lab.querySelector('span');
      if (span) {
        if (!span.id) span.id = id + '-label';
        combo.setAttribute('aria-labelledby', span.id);
      }
    }

    const w = { select, wrap, combo, list, valueEl, active: -1, open: false, typed: '', typedAt: 0 };
    widgets.set(select, w);

    // Follow programmatic value changes.
    const proto = HTMLSelectElement.prototype;
    for (const prop of ['value', 'selectedIndex']) {
      const desc = Object.getOwnPropertyDescriptor(proto, prop);
      Object.defineProperty(select, prop, {
        configurable: true,
        get() { return desc.get.call(this); },
        set(v) { desc.set.call(this, v); render(w); }
      });
    }
    new MutationObserver(() => { rebuild(w); }).observe(select, { childList: true, subtree: true, attributes: true, attributeFilter: ['disabled', 'label'] });

    combo.addEventListener('click', () => {
      if (isDisabled(w)) return;
      if (w.open) close(w); else openList(w);
    });
    combo.addEventListener('keydown', (e) => onKey(w, e));
    combo.addEventListener('blur', (e) => {
      if (w.open && !wrap.contains(e.relatedTarget)) close(w);
    });
    list.addEventListener('mousedown', (e) => e.preventDefault()); // keep focus on the combobox
    list.addEventListener('click', (e) => {
      const li = e.target.closest('[role=option]');
      if (!li || li.getAttribute('aria-disabled') === 'true') return;
      pick(w, Number(li.dataset.index));
      close(w);
      combo.focus();
    });
    list.addEventListener('mousemove', (e) => {
      const li = e.target.closest('[role=option]');
      if (li && Number(li.dataset.index) !== w.active) setActive(w, Number(li.dataset.index), false);
    });

    rebuild(w);
    return w;
  }

  function isDisabled(w) { return w.select.disabled; }
  function opts(w) { return Array.from(w.select.options); }

  function rebuild(w) {
    w.list.textContent = '';
    opts(w).forEach((o, i) => {
      const li = document.createElement('li');
      li.id = w.list.id + '-opt-' + i;
      li.className = 'ms-select-option';
      li.setAttribute('role', 'option');
      li.dataset.index = String(i);
      li.dataset.value = o.value;
      if (o.disabled) li.setAttribute('aria-disabled', 'true');
      const text = document.createElement('span');
      text.textContent = o.textContent;
      li.appendChild(text);
      const check = chevron();
      check.firstChild.setAttribute('href', SPRITE + '#check');
      check.setAttribute('class', 'icon ms-select-check');
      li.appendChild(check);
      w.list.appendChild(li);
    });
    render(w);
  }

  function render(w) {
    const sel = w.select.selectedIndex;
    const o = w.select.options[sel];
    w.valueEl.textContent = o ? o.textContent : '';
    w.combo.setAttribute('aria-disabled', isDisabled(w) ? 'true' : 'false');
    w.combo.tabIndex = isDisabled(w) ? -1 : 0;
    w.wrap.classList.toggle('is-disabled', isDisabled(w));
    Array.from(w.list.children).forEach((li, i) => {
      li.setAttribute('aria-selected', i === sel ? 'true' : 'false');
    });
  }

  function setActive(w, i, scroll) {
    const items = w.list.children;
    if (!items.length) return;
    i = Math.max(0, Math.min(items.length - 1, i));
    if (w.active >= 0 && items[w.active]) items[w.active].classList.remove('is-active');
    w.active = i;
    items[i].classList.add('is-active');
    w.combo.setAttribute('aria-activedescendant', items[i].id);
    // Scroll the list only: scrollIntoView would also scroll the page (or the
    // popup's scroller) when the list hangs past its bottom edge.
    if (scroll !== false) {
      const li = items[i];
      const list = w.list;
      if (li.offsetTop < list.scrollTop) list.scrollTop = li.offsetTop;
      else if (li.offsetTop + li.offsetHeight > list.scrollTop + list.clientHeight) {
        list.scrollTop = li.offsetTop + li.offsetHeight - list.clientHeight;
      }
    }
  }

  function nextEnabled(w, from, step) {
    const all = opts(w);
    let i = from;
    for (let n = 0; n < all.length; n++) {
      i += step;
      if (i < 0 || i >= all.length) return from;
      if (!all[i].disabled) return i;
    }
    return from;
  }

  function openList(w) {
    if (w.open || isDisabled(w)) return;
    for (const other of document.querySelectorAll('.ms-select.is-open')) {
      if (other !== w.wrap) other.querySelector('.ms-select-button').blur();
    }
    w.open = true;
    w.list.hidden = false;
    w.wrap.classList.add('is-open');
    w.combo.setAttribute('aria-expanded', 'true');
    // Open on the side with room, inside what's visible: the viewport, or
    // the scrolling area marked data-ms-scroll (the popup's), so the list
    // never makes the page taller or scrolls it. Too little room on both
    // sides: the list gets shorter and scrolls.
    w.wrap.classList.remove('drop-up');
    w.list.style.maxHeight = '';
    const r = w.combo.getBoundingClientRect();
    const box = w.wrap.closest('[data-ms-scroll]');
    const b = box ? box.getBoundingClientRect() : { top: 0, bottom: window.innerHeight };
    const below = Math.min(window.innerHeight, b.bottom) - r.bottom - 10;
    const above = r.top - Math.max(0, b.top) - 10;
    const h = Math.min(w.list.scrollHeight, 288);
    const up = h > below && above > below;
    if (up) w.wrap.classList.add('drop-up');
    const room = Math.floor(up ? above : below);
    if (room < h) w.list.style.maxHeight = Math.max(96, room) + 'px';
    setActive(w, Math.max(0, w.select.selectedIndex));
    document.addEventListener('pointerdown', w.outside = (e) => { if (!w.wrap.contains(e.target)) close(w); }, true);
  }

  function close(w) {
    if (!w.open) return;
    w.open = false;
    w.list.hidden = true;
    w.wrap.classList.remove('is-open', 'drop-up');
    w.combo.setAttribute('aria-expanded', 'false');
    w.combo.removeAttribute('aria-activedescendant');
    if (w.outside) document.removeEventListener('pointerdown', w.outside, true);
  }

  function pick(w, i) {
    const o = w.select.options[i];
    if (!o || o.disabled) return;
    if (w.select.selectedIndex === i) { render(w); return; }
    w.select.selectedIndex = i;
    w.select.dispatchEvent(new Event('input', { bubbles: true }));
    w.select.dispatchEvent(new Event('change', { bubbles: true }));
  }

  function typeahead(w, ch) {
    const now = Date.now();
    w.typed = (now - w.typedAt > 700 ? '' : w.typed) + ch.toLowerCase();
    w.typedAt = now;
    const all = opts(w);
    const start = w.open ? w.active : w.select.selectedIndex;
    for (let n = 1; n <= all.length; n++) {
      const i = (start + (w.typed.length > 1 ? n - 1 : n) + all.length) % all.length;
      if (!all[i].disabled && all[i].textContent.trim().toLowerCase().startsWith(w.typed)) return i;
    }
    return -1;
  }

  function onKey(w, e) {
    if (isDisabled(w)) return;
    const k = e.key;
    if (!w.open) {
      if (k === 'ArrowDown' || k === 'ArrowUp' || k === 'Enter' || k === ' ' || k === 'Home' || k === 'End') {
        e.preventDefault();
        openList(w);
        if (k === 'Home') setActive(w, nextEnabled(w, -1, 1));
        if (k === 'End') setActive(w, nextEnabled(w, opts(w).length, -1));
        return;
      }
      if (k.length === 1 && !e.metaKey && !e.ctrlKey && !e.altKey) {
        const i = typeahead(w, k);
        if (i >= 0) pick(w, i);
      }
      return;
    }
    switch (k) {
      case 'ArrowDown': e.preventDefault(); if (e.altKey) break; setActive(w, nextEnabled(w, w.active, 1)); break;
      case 'ArrowUp':
        e.preventDefault();
        if (e.altKey) { pick(w, w.active); close(w); break; }
        setActive(w, nextEnabled(w, w.active, -1)); break;
      case 'Home': e.preventDefault(); setActive(w, nextEnabled(w, -1, 1)); break;
      case 'End': e.preventDefault(); setActive(w, nextEnabled(w, opts(w).length, -1)); break;
      case 'PageDown': e.preventDefault(); setActive(w, w.active + 8); break;
      case 'PageUp': e.preventDefault(); setActive(w, w.active - 8); break;
      case 'Enter': case ' ': e.preventDefault(); pick(w, w.active); close(w); break;
      case 'Escape': e.preventDefault(); e.stopPropagation(); close(w); break;
      case 'Tab': pick(w, w.active); close(w); break;
      default:
        if (k.length === 1 && !e.metaKey && !e.ctrlKey && !e.altKey) {
          const i = typeahead(w, k);
          if (i >= 0) setActive(w, i);
        }
    }
  }

  globalThis.MSSelect = {
    enhance,
    enhanceAll(root) { (root || document).querySelectorAll('select').forEach(enhance); },
    /** The visible control for a <select> (for focus checks). */
    control(select) { const w = widgets.get(select); return w ? w.combo : select; },
    isBusy(select) { const w = widgets.get(select); return !!w && (w.open || document.activeElement === w.combo); },
    close(select) { const w = widgets.get(select); if (w) close(w); }
  };
})();
