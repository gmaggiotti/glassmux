import Foundation

/// JavaScript that browser commands run inside pages. `agent` is installed
/// at document start in an isolated content world (`.defaultClient`), so
/// page scripts can't see or tamper with it, while it shares the DOM.
/// `console` runs in the page's own world to see what the page logs.
///
/// Errors thrown with a `STALE:` prefix mean a ref no longer points at
/// anything; the app turns them into `stale_ref`.
enum PageScripts {
    static let agent = #"""
        (() => {
          if (window.__glassmux) return;
          const MAX_LINES = 2000, MAX_TEXT = 200;
          const state = { refs: new Map() };

          const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'META', 'LINK', 'IFRAME', 'OBJECT', 'EMBED']);
          const CONTAINERS = new Set(['navigation', 'main', 'form', 'dialog', 'list', 'listitem', 'table', 'row',
            'banner', 'contentinfo', 'complementary', 'group', 'region', 'menu', 'menubar', 'tablist', 'toolbar', 'alert']);
          const INTERACTIVE = new Set(['button', 'link', 'checkbox', 'radio', 'textbox', 'searchbox', 'combobox',
            'listbox', 'option', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'switch', 'tab', 'slider',
            'spinbutton', 'treeitem', 'clickable']);

          const clean = (s, max = MAX_TEXT) => {
            s = (s || '').replace(/\s+/g, ' ').trim();
            return s.length > max ? s.slice(0, max - 1) + '…' : s;
          };
          const quote = (s) => '"' + s.replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"';

          function visible(el) {
            if (el.hidden || el.getAttribute('aria-hidden') === 'true') return false;
            const s = getComputedStyle(el);
            if (s.display === 'none' || s.visibility === 'hidden' || s.visibility === 'collapse') return false;
            if (s.display === 'contents') return true;
            return el.getClientRects().length > 0;
          }

          function role(el) {
            const explicit = (el.getAttribute('role') || '').trim().split(/\s+/)[0];
            if (explicit && explicit !== 'presentation' && explicit !== 'none') return explicit;
            const tag = el.tagName;
            switch (tag) {
              case 'A': return el.hasAttribute('href') ? 'link' : null;
              case 'BUTTON': case 'SUMMARY': return 'button';
              case 'INPUT': {
                const t = (el.getAttribute('type') || 'text').toLowerCase();
                if (t === 'hidden') return null;
                if (['button', 'submit', 'reset', 'image'].includes(t)) return 'button';
                if (t === 'checkbox' || t === 'radio') return t;
                if (t === 'range') return 'slider';
                if (t === 'number') return 'spinbutton';
                if (t === 'search') return 'searchbox';
                if (['color', 'file', 'date', 'datetime-local', 'month', 'time', 'week'].includes(t)) return 'clickable';
                return 'textbox';
              }
              case 'TEXTAREA': return 'textbox';
              case 'SELECT': return (el.multiple || el.size > 1) ? 'listbox' : 'combobox';
              case 'OPTION': return 'option';
              case 'H1': case 'H2': case 'H3': case 'H4': case 'H5': case 'H6': return 'heading';
              case 'IMG': return el.getAttribute('alt') ? 'img' : null;
              case 'NAV': return 'navigation';
              case 'MAIN': return 'main';
              case 'FORM': return 'form';
              case 'DIALOG': return 'dialog';
              case 'UL': case 'OL': return 'list';
              case 'LI': return 'listitem';
              case 'TABLE': return 'table';
              case 'TR': return 'row';
              case 'FIELDSET': case 'DETAILS': return 'group';
              case 'ASIDE': return 'complementary';
            }
            if (el.isContentEditable && !(el.parentElement && el.parentElement.isContentEditable)) return 'textbox';
            if (el.hasAttribute('onclick') || el.tabIndex >= 0 && el.hasAttribute('tabindex')) return 'clickable';
            // Framework click handlers leave no attribute; a pointer cursor
            // that starts here (not inherited) is the best remaining hint.
            if (getComputedStyle(el).cursor === 'pointer' && el.parentElement &&
                getComputedStyle(el.parentElement).cursor !== 'pointer') return 'clickable';
            return null;
          }

          function name(el, r) {
            const by = el.getAttribute('aria-labelledby');
            if (by) {
              const text = by.split(/\s+/).map((id) => document.getElementById(id)).filter(Boolean)
                .map((n) => n.innerText).join(' ');
              if (clean(text)) return clean(text);
            }
            const aria = el.getAttribute('aria-label');
            if (aria && clean(aria)) return clean(aria);
            if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.tagName === 'SELECT') {
              if (el.labels && el.labels.length) return clean(el.labels[0].innerText);
              const t = (el.getAttribute('type') || '').toLowerCase();
              if (['submit', 'button', 'reset'].includes(t)) return clean(el.value || (t === 'submit' ? 'Submit' : ''));
              return clean(el.getAttribute('placeholder') || el.getAttribute('title') || el.getAttribute('name') || '');
            }
            if (el.tagName === 'IMG') return clean(el.getAttribute('alt'));
            if (el.tagName === 'FIELDSET') {
              const legend = el.querySelector(':scope > legend');
              return legend ? clean(legend.innerText) : '';
            }
            if (CONTAINERS.has(r)) return '';
            return clean(el.innerText || el.textContent || el.getAttribute('title') || '');
          }

          function attributes(el, r) {
            const out = [];
            if (r === 'heading') out.push('level=' + el.tagName.slice(1));
            if (r === 'checkbox' || r === 'radio' || r === 'switch') out.push(el.checked || el.getAttribute('aria-checked') === 'true' ? 'checked' : 'unchecked');
            if (el.disabled || el.getAttribute('aria-disabled') === 'true') out.push('disabled');
            const expanded = el.getAttribute('aria-expanded');
            if (expanded) out.push(expanded === 'true' ? 'expanded' : 'collapsed');
            if (el.tagName === 'DETAILS') out.push(el.open ? 'expanded' : 'collapsed');
            if (el.getAttribute('aria-selected') === 'true' || (r === 'option' && el.selected)) out.push('selected');
            if (r === 'link') {
              const href = el.getAttribute('href');
              if (href && !href.startsWith('javascript:')) out.push('url=' + clean(href, 120));
            }
            return out;
          }

          function value(el, r) {
            if (r === 'textbox' || r === 'searchbox' || r === 'spinbutton' || r === 'slider') {
              const v = el.isContentEditable ? el.innerText : el.value;
              if (v) return el.type === 'password' ? '••••' : clean(v, 80);
            }
            if (r === 'combobox' && el.tagName === 'SELECT' && el.selectedOptions.length) {
              return clean(el.selectedOptions[0].text, 80);
            }
            return '';
          }

          function childNodes(node) {
            const kids = [];
            if (node.shadowRoot) kids.push(...node.shadowRoot.childNodes);
            kids.push(...node.childNodes);
            return kids;
          }

          // Returns lines; text-only runs merge into one "text:" line so
          // "Hello <b>world</b>" stays one line.
          function walk(node, depth, interactiveOnly, lines) {
            const pad = '  '.repeat(depth);
            for (const child of childNodes(node)) {
              if (lines.length >= MAX_LINES) return;
              if (child.nodeType === Node.TEXT_NODE) {
                if (interactiveOnly) continue;
                const t = clean(child.textContent);
                if (t) lines.push({ text: true, line: pad + '- text: ' + t, depth });
                continue;
              }
              if (child.nodeType !== Node.ELEMENT_NODE || SKIP.has(child.tagName) || !visible(child)) continue;
              // A label's text is already its control's name.
              if (child.tagName === 'LABEL' && child.control) {
                walk(child, depth, true, lines);
                continue;
              }
              const r = role(child);
              if (r && INTERACTIVE.has(r)) {
                const ref = 'e' + (state.refs.size + 1);
                state.refs.set(ref, child);
                const n = name(child, r), v = value(child, r), attrs = attributes(child, r);
                attrs.push('ref=' + ref);
                let line = pad + '- ' + r + (n ? ' ' + quote(n) : '') + ' [' + attrs.join(', ') + ']';
                if (v) line += ': ' + v;
                lines.push({ line, depth });
                if (r === 'listbox' || r === 'combobox' && child.tagName !== 'SELECT') walk(child, depth + 1, interactiveOnly, lines);
                continue;
              }
              if (r === 'heading' || r === 'img') {
                if (!interactiveOnly) {
                  const n = name(child, r);
                  if (n) lines.push({ line: pad + '- ' + r + ' ' + quote(n) + (r === 'heading' ? ' [level=' + child.tagName.slice(1) + ']' : ''), depth });
                }
                if (r === 'heading') walk(child, depth, true, lines); // links inside headings
                continue;
              }
              if (r && CONTAINERS.has(r) && !interactiveOnly) {
                const inner = [];
                walk(child, depth + 1, interactiveOnly, inner);
                if (!inner.length) continue;
                const n = name(child, r);
                if (inner.every((l) => l.text && l.depth === depth + 1) && (r === 'listitem')) {
                  lines.push({ line: pad + '- ' + r + ': ' + clean(child.innerText), depth });
                } else {
                  lines.push({ line: pad + '- ' + r + (n ? ' ' + quote(n) : '') + ':', depth });
                  lines.push(...inner);
                }
                continue;
              }
              // Generic element: its children at the same depth.
              const inner = [];
              walk(child, depth, interactiveOnly, inner);
              if (inner.length > 1 && inner.every((l) => l.text && l.depth === depth)) {
                const t = clean(child.innerText);
                if (t) lines.push({ text: true, line: pad + '- text: ' + t, depth });
              } else {
                lines.push(...inner);
              }
            }
          }

          function snapshot(interactiveOnly) {
            state.refs = new Map();
            const lines = [];
            if (document.body) walk(document.body, 0, interactiveOnly, lines);
            let text = lines.slice(0, MAX_LINES).map((l) => l.line).join('\n');
            if (lines.length >= MAX_LINES) text += '\n… (cut at ' + MAX_LINES + ' lines; try snapshot -i or get text SELECTOR)';
            if (!text) text = interactiveOnly ? '(nothing to interact with)' : '(empty page)';
            return text;
          }

          function resolve(ref) {
            const el = state.refs.get(ref);
            if (!el || !el.isConnected) {
              throw new Error('STALE:ref ' + ref + " doesn't exist anymore (the page changed or was reloaded); take a new snapshot");
            }
            return el;
          }

          function prepare(el) {
            el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
            if (el.disabled) throw new Error('that element is disabled');
          }

          function click(ref) {
            const el = resolve(ref);
            prepare(el);
            const r = el.getBoundingClientRect();
            const opts = { bubbles: true, cancelable: true, composed: true, view: window, button: 0,
              clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
            el.dispatchEvent(new PointerEvent('pointerdown', opts));
            el.dispatchEvent(new MouseEvent('mousedown', opts));
            if (typeof el.focus === 'function') el.focus({ preventScroll: true });
            el.dispatchEvent(new PointerEvent('pointerup', opts));
            el.dispatchEvent(new MouseEvent('mouseup', opts));
            el.click();
          }

          function setValue(el, text) {
            const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, text);
          }

          function fill(ref, text) {
            const el = resolve(ref);
            prepare(el);
            el.focus({ preventScroll: true });
            if (el.tagName === 'SELECT') {
              const option = [...el.options].find((o) => o.value === text || o.text.trim() === text);
              if (!option) throw new Error('no option "' + text + '"; options are: ' + [...el.options].map((o) => o.text.trim()).join(', '));
              el.value = option.value;
            } else if (el.tagName === 'INPUT' && ['checkbox', 'radio'].includes(el.type)) {
              throw new Error('use click for checkboxes and radio buttons');
            } else if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') {
              setValue(el, text);
            } else if (el.isContentEditable) {
              el.textContent = text;
            } else {
              throw new Error(ref + " isn't a text field; click it, or use type after focusing a field");
            }
            el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
          }

          function focused() {
            let el = document.activeElement;
            while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
            return el;
          }

          function insert(el, text) {
            if (el.isContentEditable) {
              document.execCommand('insertText', false, text);
              return;
            }
            const start = el.selectionStart ?? el.value.length, end = el.selectionEnd ?? el.value.length;
            setValue(el, el.value.slice(0, start) + text + el.value.slice(end));
            try { el.setSelectionRange(start + text.length, start + text.length); } catch (e) {}
            el.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, data: text, inputType: 'insertText' }));
          }

          const editable = (el) => el && (el.isContentEditable || el.tagName === 'TEXTAREA' ||
            el.tagName === 'INPUT' && !['checkbox', 'radio', 'button', 'submit', 'reset', 'file', 'image'].includes(el.type));

          function key(target, type, k, mods) {
            return target.dispatchEvent(new KeyboardEvent(type, Object.assign({ key: k, bubbles: true, cancelable: true, composed: true }, mods)));
          }

          function type(text) {
            const el = focused();
            if (!editable(el)) throw new Error('no text field has focus; click or fill one first');
            for (const ch of text) {
              if (!key(el, 'keydown', ch, {})) continue;
              key(el, 'keypress', ch, {});
              insert(el, ch);
              key(el, 'keyup', ch, {});
            }
            el.dispatchEvent(new Event('change', { bubbles: true }));
          }

          const KEYS = { enter: 'Enter', return: 'Enter', tab: 'Tab', escape: 'Escape', esc: 'Escape',
            backspace: 'Backspace', delete: 'Delete', space: ' ', arrowup: 'ArrowUp', arrowdown: 'ArrowDown',
            arrowleft: 'ArrowLeft', arrowright: 'ArrowRight', up: 'ArrowUp', down: 'ArrowDown', left: 'ArrowLeft',
            right: 'ArrowRight', home: 'Home', end: 'End', pageup: 'PageUp', pagedown: 'PageDown' };

          function focusables() {
            return [...document.querySelectorAll('a[href], button, input, select, textarea, summary, [tabindex], [contenteditable]')]
              .filter((e) => !e.disabled && e.tabIndex >= 0 && visible(e));
          }

          function press(combo) {
            const parts = combo.split('+');
            const raw = parts.pop();
            const mods = { shiftKey: false, ctrlKey: false, altKey: false, metaKey: false };
            for (const m of parts.map((p) => p.toLowerCase())) {
              if (m === 'shift') mods.shiftKey = true;
              else if (m === 'control' || m === 'ctrl') mods.ctrlKey = true;
              else if (m === 'alt' || m === 'option') mods.altKey = true;
              else if (m === 'meta' || m === 'cmd' || m === 'command') mods.metaKey = true;
              else throw new Error('unknown modifier ' + m + '; use Shift, Control, Alt or Meta');
            }
            const k = KEYS[raw.toLowerCase()] || raw;
            if (k.length !== 1 && !Object.values(KEYS).includes(k) && !/^F\d+$/.test(k)) {
              throw new Error('unknown key ' + raw + '; try Enter, Tab, Escape, Backspace, ArrowDown or a single character');
            }
            const el = focused() || document.body;
            const proceed = key(el, 'keydown', k, mods);
            if (proceed) {
              const plain = !mods.ctrlKey && !mods.metaKey && !mods.altKey;
              if (k === 'Enter' && plain) {
                if (el.tagName === 'INPUT' && el.form) {
                  el.form.requestSubmit();
                } else if (el.tagName === 'A' || el.tagName === 'BUTTON' || el.getAttribute('role') === 'button') {
                  el.click();
                }
              } else if (k === 'Tab' && !mods.ctrlKey && !mods.metaKey) {
                const list = focusables();
                const i = list.indexOf(el);
                const next = list[(i + (mods.shiftKey ? -1 : 1) + list.length) % list.length];
                if (next) next.focus();
              } else if (k === ' ' && plain && (el.tagName === 'BUTTON' || (el.tagName === 'INPUT' && ['checkbox', 'radio'].includes(el.type)))) {
                el.click();
              } else if (k === 'Backspace' && plain && editable(el) && !el.isContentEditable) {
                const s = el.selectionStart ?? el.value.length, e = el.selectionEnd ?? s;
                const from = s === e ? Math.max(0, s - 1) : s;
                setValue(el, el.value.slice(0, from) + el.value.slice(e));
                try { el.setSelectionRange(from, from); } catch (err) {}
                el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'deleteContentBackward' }));
              } else if (k.length === 1 && plain && editable(el)) {
                key(el, 'keypress', k, mods);
                insert(el, k);
              }
            }
            key(focused() || document.body, 'keyup', k, mods);
          }

          function scroll(direction, pixels) {
            const vertical = direction === 'up' || direction === 'down';
            const amount = pixels || Math.round((vertical ? innerHeight : innerWidth) * 0.8);
            const sign = direction === 'up' || direction === 'left' ? -1 : 1;
            window.scrollBy({ left: vertical ? 0 : sign * amount, top: vertical ? sign * amount : 0, behavior: 'instant' });
            return 'scrolled to ' + Math.round(scrollX) + ',' + Math.round(scrollY);
          }

          function find(selector) {
            const el = selector ? document.querySelector(selector) : document.body;
            if (!el) throw new Error('nothing matches ' + selector);
            return el;
          }

          function check(kind, value) {
            if (kind === 'selector') { const el = document.querySelector(value); return !!el && visible(el); }
            if (kind === 'text') return !!document.body && document.body.innerText.includes(value);
            if (kind === 'loadState') return value === 'load' ? document.readyState === 'complete' : document.readyState !== 'loading';
            return false;
          }

          Object.defineProperty(window, '__glassmux', { value: Object.freeze({
            snapshot, click, fill, type, press, scroll, check,
            text: (s) => find(s).innerText, html: (s) => find(s).outerHTML,
          }) });
        })();
        """#

    /// Forwards console output and uncaught errors to the app.
    static let console = #"""
        (() => {
          const post = (level, args) => {
            try {
              const message = args.map((a) => {
                if (a instanceof Error) return String(a) + (a.stack ? '\n' + a.stack : '');
                if (typeof a === 'object' && a !== null) { try { return JSON.stringify(a); } catch (e) { return String(a); } }
                return String(a);
              }).join(' ');
              window.webkit.messageHandlers.glassmuxConsole.postMessage({ level, message: message.slice(0, 4000) });
            } catch (e) {}
          };
          for (const level of ['log', 'info', 'warn', 'error', 'debug']) {
            const original = console[level];
            console[level] = function (...args) { post(level, args); return original.apply(this, args); };
          }
          window.addEventListener('error', (e) => post('error', [e.error || e.message]));
          window.addEventListener('unhandledrejection', (e) => post('error', ['Unhandled rejection:', e.reason]));
        })();
        """#
}
