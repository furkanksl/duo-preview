import WebKit

/// JavaScript that makes a page behave as if it were in Safari on the phone.
@MainActor
enum SiteBridge {
    /// Runs apart from the page's own scripts, so neither can disturb the other.
    static let world = WKContentWorld.world(name: "DuoWebsite")
    static let message = "duo"

    /// In the page's world: the parts of the environment a site can read.
    static let environment = """
    (() => {
      const define = (target, name, get) => {
        try { Object.defineProperty(target, name, {configurable: true, enumerable: true, get}); } catch {}
      };
      define(Navigator.prototype, 'maxTouchPoints', () => 5);
      define(Navigator.prototype, 'platform', () => 'iPhone');

      // WebKit on a Mac always says it has a mouse. Put a phone's answers into the page's media queries:
      // a finger is coarse and can't hover.
      const yes = '(min-width: 0px)', no = '(min-width: 9999999px)';
      const adapt = query => query.replace(/\\(\\s*(?:any-)?(pointer|hover)\\s*(?::\\s*([a-z-]+)\\s*)?\\)/gi, (_, feature, value) =>
        (feature.toLowerCase() === 'pointer' ? !value || value.toLowerCase() === 'coarse' : value?.toLowerCase() === 'none') ? yes : no);
      const ask = window.matchMedia;
      window.matchMedia = function matchMedia(query) {
        const next = adapt(String(query)), list = ask.call(window, next);
        if (next !== String(query)) define(list, 'media', () => String(query));
        return list;
      };
      const adaptMedia = media => { const next = adapt(media.mediaText); if (next !== media.mediaText) media.mediaText = next; };
      const adaptRules = rules => {
        for (const rule of rules) {
          if (rule.media) adaptMedia(rule.media);
          if (rule.styleSheet) adaptSheet(rule.styleSheet);
          if (rule.cssRules) adaptRules(rule.cssRules);
        }
      };
      const adaptSheet = sheet => {
        if (!sheet) return;
        adaptMedia(sheet.media);
        // A stylesheet from another site can't be read.
        try { adaptRules(sheet.cssRules); } catch {}
      };
      const watch = root => {
        root.addEventListener('load', event => event.target.sheet && adaptSheet(event.target.sheet), true);
        new MutationObserver(changes => {
          const styles = new Set();
          for (const {target, addedNodes} of changes) {
            const owner = target.nodeType === Node.TEXT_NODE ? target.parentNode : target;
            if (owner instanceof HTMLStyleElement) styles.add(owner);
            for (const node of addedNodes) {
              if (node instanceof HTMLStyleElement) styles.add(node);
              else if (node.firstElementChild) for (const style of node.querySelectorAll('style')) styles.add(style);
            }
          }
          for (const style of styles) adaptSheet(style.sheet);
        }).observe(root, {childList: true, subtree: true, characterData: true});
      };
      watch(document);
      const attach = Element.prototype.attachShadow;
      Element.prototype.attachShadow = function attachShadow(options) {
        const root = attach.call(this, options);
        watch(root);
        return root;
      };
      // Styles a script writes never pass through the document.
      const adaptText = text => String(text).replace(/@(?:media|import)[^{;]+/gi, adapt);
      for (const [type, names] of [[CSSStyleSheet, ['insertRule', 'replace', 'replaceSync']], [CSSGroupingRule, ['insertRule']]]) {
        for (const name of names) {
          const write = type.prototype[name];
          type.prototype[name] = function (text, ...rest) { return write.call(this, adaptText(text), ...rest); };
        }
      }

      const host = {width: 0, height: 0, landscape: false, keyboard: null, pan: 0};
      for (const [name, key] of [['width', 'width'], ['height', 'height'], ['availWidth', 'width'], ['availHeight', 'height']]) {
        const real = Object.getOwnPropertyDescriptor(Screen.prototype, name)?.get;
        define(Screen.prototype, name, function () { return host[key] || real?.call(this); });
      }
      for (const name of ['outerWidth', 'outerHeight']) {
        const real = Object.getOwnPropertyDescriptor(window, name)?.get;
        define(window, name, () => host[name] || real?.call(window));
      }
      const viewport = window.visualViewport;
      if (viewport) {
        const real = name => Object.getOwnPropertyDescriptor(VisualViewport.prototype, name).get.bind(viewport);
        const height = real('height'), offsetTop = real('offsetTop'), pageTop = real('pageTop');
        define(viewport, 'height', () => host.keyboard === null ? height() : Math.min(height(), host.keyboard));
        define(viewport, 'offsetTop', () => offsetTop() + host.pan);
        define(viewport, 'pageTop', () => pageTop() + host.pan);
      }

      class Touch {
        constructor(init) { Object.assign(this, {identifier: 0, radiusX: 12, radiusY: 12, rotationAngle: 0, force: 1}, init); }
      }
      class TouchEvent extends UIEvent {
        constructor(type, init = {}) {
          super(type, init);
          for (const key of ['touches', 'targetTouches', 'changedTouches']) this[key] = init[key] ?? [];
          this.altKey = this.ctrlKey = this.metaKey = this.shiftKey = false;
        }
      }
      const list = touches => Object.assign(touches, {item: index => touches[index] ?? null});
      if (!('ontouchstart' in window)) {
        window.Touch = Touch;
        window.TouchEvent = TouchEvent;
        for (const target of [window, Document.prototype, HTMLElement.prototype]) {
          for (const type of ['touchstart', 'touchmove', 'touchend', 'touchcancel']) {
            const handlers = new WeakMap();
            Object.defineProperty(target, 'on' + type, {
              configurable: true,
              enumerable: true,
              get() { return handlers.get(this ?? window) ?? null; },
              set(handler) {
                const self = this ?? window;
                const old = handlers.get(self);
                if (old) self.removeEventListener(type, old);
                handlers.set(self, handler);
                if (typeof handler === 'function') self.addEventListener(type, handler);
              }
            });
          }
        }
      }

      let target = null;
      Object.defineProperty(window, '__duo', {value: {
        configure(next) {
          const before = JSON.stringify(host);
          Object.assign(host, next);
          if (JSON.stringify(host) === before) return;
          viewport?.dispatchEvent(new Event('resize'));
          viewport?.dispatchEvent(new Event('scroll'));
        },
        // Returns 'drag' when the page wants the finger's movement itself.
        touch(phase, x, y) {
          if (phase === 'start') target = document.elementFromPoint(x, y);
          if (!target) return '';
          const point = new window.Touch({target, clientX: x, clientY: y, pageX: x + scrollX, pageY: y + scrollY, screenX: x, screenY: y});
          const live = phase === 'end' || phase === 'cancel' ? [] : [point];
          const allowed = target.dispatchEvent(new window.TouchEvent('touch' + phase, {
            bubbles: true, composed: true, cancelable: true, view: window,
            touches: list([...live]), targetTouches: list([...live]), changedTouches: list([point])
          }));
          if (!allowed) return 'drag';
          if (phase !== 'start') return '';
          for (let node = target; node instanceof Element; node = node.parentElement ?? node.getRootNode().host) {
            if (node.matches('input[type=range], select, [draggable=true]')) return 'drag';
            if (getComputedStyle(node).touchAction === 'none') return 'drag';
          }
          return '';
        }
      }});
    })();
    """

    static let source = """
    (() => {
      const post = body => window.webkit.messageHandlers.duo.postMessage(body);
      const main = window === window.top;

      function active() {
        let element = document.activeElement;
        while (element?.shadowRoot?.activeElement) element = element.shadowRoot.activeElement;
        return element;
      }
      function editable(element) {
        if (!element || element.disabled || element.readOnly) return false;
        if (element.isContentEditable || element instanceof HTMLTextAreaElement) return true;
        return element instanceof HTMLInputElement &&
          ['text', 'search', 'email', 'url', 'tel', 'password', 'number'].includes(element.type);
      }

      const frame = Date.now().toString(36) + Math.random().toString(36);
      let previous = null, glide = null;
      function report() {
        const element = active();
        const current = editable(element) && element.inputMode !== 'none' ? element : null;
        if (current === previous) return;
        previous = current;
        written = null;
        const fields = current ? fieldList() : [], place = fields.indexOf(current);
        const complete = (current?.getAttribute('autocomplete') || '').toLowerCase(), form = current?.form;
        // iOS offers saved passwords beside the user name as well, but not where a new account is being made.
        const secret = form && [...form.elements].find(element => element.type === 'password');
        const login = current?.type === 'password' || /username|current-password/.test(complete) && !(secret && fresh(secret)) ||
          !!secret && !fresh(secret) && ['text', 'email', 'tel'].includes(current.type) &&
          fields.filter(field => field.form === form && field.type !== 'password').at(-1) === current;
        post({
          type: 'focus', focused: !!current, frame,
          inputType: current?.type || (current ? 'text' : ''), inputMode: current?.inputMode || '',
          returnKey: current?.enterKeyHint || '',
          action: !!form?.getAttribute('action') && current.type !== 'textarea',
          digits: ['[0-9]*', '\\d*'].includes(current?.getAttribute?.('pattern')), login,
          fresh: fresh(current), empty: !!current && !current.value, longest: current?.maxLength ?? -1,
          corrects: !!current && current.getAttribute('autocorrect') !== 'off' && current.spellcheck !== false,
          capitals: (current?.getAttribute('autocapitalize') || form?.getAttribute('autocapitalize') || 'sentences').toLowerCase(),
          before: before(current), previous: place > 0, next: place >= 0 && place < fields.length - 1
        });
      }
      function fieldList() {
        return [...document.querySelectorAll('input, textarea, select, [contenteditable=true]')]
          .filter(element => (editable(element) || element.matches('select')) && element.getClientRects().length);
      }
      // Fields that belong together, whether or not the page put a form around them.
      const mates = form => fieldList().filter(field => field.localName === 'input' && field.form === form);
      // Whether a password field is for a new password. Without autocomplete, a pair of them is, and so is all but the first of three.
      function fresh(field) {
        if (field?.type !== 'password') return false;
        if (/new-password/.test(field.autocomplete)) return true;
        const secrets = mates(field.form).filter(mate => mate.type === 'password');
        if (secrets.some(secret => /current-password|new-password/.test(secret.autocomplete))) return false;
        return secrets.length === 2 || secrets.length > 2 && secrets.indexOf(field) > 0;
      }
      // The field for the user name: the one that says so, or the last one before the password.
      function nameField(fields) {
        const said = pattern => fields.find(field => pattern.test(field.autocomplete) && field.type !== 'password');
        const first = fields.findIndex(field => field.type === 'password');
        const plain = (first < 0 ? fields : fields.slice(0, first)).filter(field => ['text', 'email', 'tel'].includes(field.type) && field.autocomplete !== 'one-time-code');
        return said(/username/) ?? said(/email/) ?? plain.findLast(field => field.type === 'email') ?? plain.at(-1);
      }
      // Tells the app what a form is being sent with, and later whether the form has gone, for sites that don't load a new page.
      let watch = 0;
      function sending(form) {
        const fields = mates(form), name = nameField(fields)?.value ?? '';
        const filled = fields.filter(field => field.type === 'password' && field.value);
        clearInterval(watch);
        if (!filled.length) {
          if (name && !fields.some(field => field.type === 'password') && /username|email/.test(nameField(fields).autocomplete + nameField(fields).type)) post({type: 'signIn', name, password: ''});
          return;
        }
        const chosen = filled.find(fresh) ?? filled[0];
        post({type: 'signIn', name, password: chosen.value, fresh: fresh(chosen)});
        let left = 60;
        watch = setInterval(() => {
          if (!chosen.getClientRects().length) { clearInterval(watch); post({type: 'signedIn'}); } else if (!--left) clearInterval(watch);
        }, 250);
      }
      document.addEventListener('submit', event => sending(event.target), true);
      document.addEventListener('click', event => {
        const button = event.target.closest?.('button, input[type=button], [role=button]');
        // Buttons that send a form have just been heard from above.
        if (!button || button.form && button.type === 'submit' || /cancel|close|show|hide|forgot|reset/i.test(name(button))) return;
        sending(button.form ?? null);
      });
      document.addEventListener('keydown', event => {
        if (event.key === 'Enter' && event.target.type === 'password' && !event.target.form) sending(null);
      }, true);

      // The last few letters before the caret, for suggestions and capitals. Never those of a password.
      let written = null;
      function before(element) {
        if (!element || element.type === 'password') return '';
        if (element.isContentEditable) {
          const {anchorNode: node, anchorOffset: offset} = getSelection();
          return node?.nodeType === 3 ? node.data.slice(Math.max(0, offset - 60), offset) : '';
        }
        const caret = element.selectionStart;
        return caret === null ? element.value.slice(-60) : element.value.slice(Math.max(0, caret - 60), caret);
      }
      const typed = () => {
        if (!previous || previous.type === 'password' || previous !== active()) return;
        const text = before(previous);
        if (text !== written) post({type: 'typing', before: written = text, frame});
      };
      document.addEventListener('input', typed, true);
      document.addEventListener('selectionchange', typed);
      document.addEventListener('focusin', report, true);
      document.addEventListener('focusout', () => setTimeout(report, 0), true);

      const style = document.createElement('style');
      style.textContent = '::-webkit-scrollbar { display: none !important } ::-webkit-resizer { background: transparent !important } html { -webkit-tap-highlight-color: transparent }';
      const install = () => document.documentElement?.append(style);
      document.documentElement ? install() : addEventListener('DOMContentLoaded', install, {once: true});

      let collapsed = false;
      if (main) {
        // Safari shrinks its bar when you read down the page and restores it when you head back up.
        let last = 0, travel = 0;
        document.addEventListener('scroll', event => {
          if (event.target !== document) return;
          const y = Math.max(0, scrollY), delta = y - last;
          last = y;
          travel = Math.sign(delta) === Math.sign(travel) ? travel + delta : delta;
          const end = document.documentElement.scrollHeight - innerHeight;
          const next = y < 8 ? false : travel > 36 && y > 60 ? true : travel < -36 && y < end - 60 ? false : collapsed;
          if (next !== collapsed) { collapsed = next; post({type: 'scroll', collapsed}); }
        }, {capture: true, passive: true});
        const meta = () => post({type: 'meta', viewport: document.querySelector('meta[name=viewport]')?.content ?? null});
        document.readyState === 'loading' ? addEventListener('DOMContentLoaded', meta, {once: true}) : meta();
      }

      // WebKit on a Mac always answers env(safe-area-inset-*) with 0, so point the page's styles at values of our own.
      // Only an iPhone on its side has any, and until one is seen the page's styles are left alone.
      const safe = document.createElement('style');
      let adapting = false;
      const own = text => text.replace(/env\\(\\s*safe-area-inset-(top|right|bottom|left)/gi, 'var(--duo-safe-area-inset-$1');
      function adaptRules(rules) {
        for (const rule of rules) {
          if (rule.style?.cssText.includes('safe-area-inset') && /env\\(/i.test(rule.style.cssText)) rule.style.cssText = own(rule.style.cssText);
          if (rule.cssRules) adaptRules(rule.cssRules);
          if (rule.styleSheet) adaptSheet(rule.styleSheet);
        }
      }
      // A stylesheet from another site can't be read.
      function adaptSheet(sheet) { try { adaptRules(sheet.cssRules); } catch {} }
      function adapt() {
        for (const sheet of [...document.styleSheets, ...document.adoptedStyleSheets]) adaptSheet(sheet);
        for (const element of document.querySelectorAll('[style*="safe-area-inset"]')) {
          if (/env\\(/i.test(element.style.cssText)) element.style.cssText = own(element.style.cssText);
        }
      }
      function setSafeArea(insets) {
        const sides = Object.entries(insets);
        if (!adapting && sides.every(([, size]) => !size)) return;
        safe.textContent = `:root { ${sides.map(([side, size]) => `--duo-safe-area-inset-${side}: ${size}px`).join('; ')} }`;
        if (!safe.isConnected) document.documentElement?.append(safe);
        adapt();
        if (adapting) return;
        adapting = true;
        document.addEventListener('load', event => event.target instanceof HTMLLinkElement && adapt(), true);
        addEventListener('load', adapt);
        new MutationObserver(changes => {
          const styled = node => node !== safe && (node instanceof HTMLStyleElement || node.parentNode instanceof HTMLStyleElement ||
            node instanceof Element && !!node.querySelector('style, [style*="safe-area-inset"]') || node instanceof Element && node.matches('[style*="safe-area-inset"]'));
          if (changes.some(change => [...change.addedNodes].some(styled))) adapt();
        }).observe(document, {childList: true, subtree: true});
      }

      const interactive = 'a[href], button, input:not([type=hidden]), select, textarea, summary, label[for], [role=button], [role=link], [role=tab], [role=checkbox], [role=menuitem], [onclick], [tabindex]:not([tabindex="-1"]), [contenteditable=""], [contenteditable=true]';
      function path(element) {
        const root = element.getRootNode(), outer = root.host ?? root.defaultView?.frameElement;
        const before = outer && root !== document ? path(outer) + ' >> ' : '';
        const parts = [];
        for (let node = element; node && node !== root.documentElement; node = node.parentElement) {
          if (node.id && root.querySelectorAll('#' + CSS.escape(node.id)).length === 1) { parts.unshift('#' + CSS.escape(node.id)); break; }
          const same = [...(node.parentElement?.children ?? [])].filter(other => other.tagName === node.tagName);
          parts.unshift(node.tagName.toLowerCase() + (same.length > 1 ? `:nth-of-type(${same.indexOf(node) + 1})` : ''));
        }
        return before + parts.join(' > ');
      }
      const inside = element => element.shadowRoot ?? (element.localName === 'iframe' ? element.contentDocument : null);
      function* everything(root, selector) {
        yield* root.querySelectorAll(selector);
        for (const element of root.querySelectorAll('*')) { const inner = inside(element); if (inner) yield* everything(inner, selector); }
      }
      // A CSS selector, `outer >> inner` to go into a frame or shadow root, or `text=` and the words on it.
      function find(selector) {
        if (selector.startsWith('text=')) {
          const wanted = selector.slice(5).trim().replace(/\\s+/g, ' ').toLowerCase();
          const shown = [...everything(document, interactive), ...everything(document, 'body *')].filter(element => element.getClientRects().length);
          const said = element => name(element).toLowerCase();
          const match = shown.find(element => said(element) === wanted) ?? shown.filter(element => said(element).includes(wanted)).at(wanted ? 0 : Infinity);
          if (!match) throw new Error('Nothing on the page says “' + selector.slice(5) + '”.');
          return match.matches(interactive) ? match : match.closest(interactive) ?? [...match.querySelectorAll('*')].reverse().find(element => said(element).includes(wanted)) ?? match;
        }
        let root = document, element;
        for (const step of selector.split(' >> ')) {
          if (!root) throw new Error('That frame belongs to another site. Tap it by position instead.');
          element = root.querySelector(step);
          if (!element) throw new Error('No element matches ' + selector);
          root = inside(element);
        }
        return element;
      }
      // Where an element is in the whole page's viewport, whichever frame it is in.
      function place(element) {
        const box = element.getBoundingClientRect();
        let {x, y} = box;
        for (let frame = element.ownerDocument.defaultView?.frameElement; frame; frame = frame.ownerDocument.defaultView?.frameElement) {
          const edge = frame.getBoundingClientRect();
          x += edge.x + frame.clientLeft;
          y += edge.y + frame.clientTop;
        }
        return new DOMRect(x, y, box.width, box.height);
      }
      function topmost(x, y) {
        let element = document.elementFromPoint(x, y);
        while (element) {
          const inner = inside(element), edge = element.localName === 'iframe' ? element.getBoundingClientRect() : null;
          if (edge) { x -= edge.x + element.clientLeft; y -= edge.y + element.clientTop; }
          const next = inner?.elementFromPoint(x, y);
          if (!next || next === element) break;
          element = next;
        }
        return element;
      }
      // Things that would open one of the Mac's own menus or panels, and what to use instead.
      function opens(element) {
        const control = element?.closest('select, input[type=file], label')?.control ?? element?.closest('select, input[type=file]');
        return control?.localName === 'select' ? 'select' : control?.type === 'file' ? 'upload' : null;
      }
      const changed = element => {
        for (const type of ['input', 'change']) element.dispatchEvent(new Event(type, {bubbles: true, composed: true}));
      };
      const name = element => (element.getAttribute('aria-label') || element.labels?.[0]?.innerText || element.innerText ||
        element.placeholder || element.title || element.alt || element.value || '').trim().replace(/\\s+/g, ' ').slice(0, 90);

      globalThis.duoSite = {
        report,
        setSafeArea,
        setCollapsed(value) { collapsed = value; },
        // Focusing a field makes WebKit glide to it, which would carry anything measured meanwhile away.
        async still(selector) {
          const element = find(selector);
          for (let calm = 0, tries = 0, last = place(element); calm < 3 && tries < 30; tries++) {
            await new Promise(done => setTimeout(done, 30));
            const box = place(element);
            calm = Math.abs(box.top - last.top) < .5 && Math.abs(box.left - last.left) < .5 ? calm + 1 : 0;
            last = box;
          }
        },
        // Scrolls a match into view and returns the point a finger would press.
        locate(selector, visible) {
          const element = find(selector);
          let box = place(element);
          if (box.top < 0 || box.left < 0 || box.bottom > visible || box.right > innerWidth) {
            element.scrollIntoView({block: 'center', inline: 'nearest', behavior: 'instant'});
            // Centred in the whole viewport may still be behind the keyboard.
            scrollBy({top: (visible - innerHeight) / -2, behavior: 'instant'});
            box = place(element);
          }
          if (!box.width || !box.height) throw new Error(selector + ' is not visible.');
          const x = Math.min(innerWidth - 1, Math.max(0, box.left + box.width / 2));
          const y = Math.max(0, box.top + box.height / 2);
          const top = topmost(x, y), related = top && (element.contains(top) || top.contains(element) || top.closest('label')?.control === element);
          return {x, y, covered: !!top && !related ? path(top) : null, opens: opens(element)};
        },
        opens(x, y) { return opens(topmost(x, y)); },
        pickFiles(selector) {
          const element = find(selector), input = element.control ?? element;
          if (input.type !== 'file') throw new Error(selector + ' is not a file field.');
          input.click();
        },
        choose(selector, wanted) {
          const element = find(selector), list = element.control ?? element;
          if (list.localName !== 'select') throw new Error(selector + ' is not a dropdown.');
          const options = [...list.options], label = option => option.label.trim();
          const chosen = wanted.map(want => options.find(option => option.value === want) ?? options.find(option => label(option) === want.trim()) ??
            options.find(option => label(option).toLowerCase() === want.trim().toLowerCase()));
          const missing = chosen.findIndex(option => !option);
          if (missing >= 0) throw new Error('There is no option “' + wanted[missing] + '”. Choose from: ' + options.map(label).join(', '));
          if (list.disabled || chosen.some(option => option.disabled)) throw new Error('That option is disabled.');
          if (chosen.length > 1 && !list.multiple) throw new Error(selector + ' takes one option.');
          for (const option of options) option.selected = chosen.includes(option);
          changed(list);
          return chosen.map(label).join(', ');
        },
        fill(selector, text) {
          const element = find(selector), field = element.control ?? element;
          if (field.disabled || field.readOnly) throw new Error(selector + ' cannot be edited.');
          field.focus();
          if (field.isContentEditable) field.textContent = text;
          else if (['input', 'textarea'].includes(field.localName) && !['checkbox', 'radio', 'file', 'button', 'submit'].includes(field.type)) {
            field.value = text;
            // Dates, colours and numbers drop what they can't hold.
            if (text && !field.value) throw new Error('A ' + field.type + ' field did not accept “' + text + '”.' + (field.type === 'date' ? ' Use 2027-01-31.' : ''));
          } else throw new Error(selector + ' is not a text field.');
          changed(field);
          report();
        },
        focus(selector) {
          const element = find(selector);
          element.focus();
          if (element !== element.getRootNode().activeElement) throw new Error('The element cannot receive focus.');
          report();
        },
        inspect() {
          const elements = [...everything(document, interactive)].flatMap(element => {
            const box = place(element);
            if (!box.width || !box.height || getComputedStyle(element).visibility === 'hidden') return [];
            const entry = {selector: path(element), role: element.getAttribute('role') || element.tagName.toLowerCase(), name: name(element),
              x: Math.round(box.x), y: Math.round(box.y), width: Math.round(box.width), height: Math.round(box.height),
              visible: box.bottom > 0 && box.top < innerHeight && box.right > 0 && box.left < innerWidth};
            if (element.type) entry.type = element.type;
            if (element.value && element.type !== 'password' && 'value' in element) entry.value = String(element.value).slice(0, 200);
            if (['checkbox', 'radio'].includes(element.type)) entry.checked = element.checked;
            if (element.localName === 'select') entry.options = [...element.options].slice(0, 60).map(option => option.label.trim());
            if (element.disabled) entry.disabled = true;
            if (element === active()) entry.focused = true;
            return [entry];
          });
          const root = document.documentElement;
          return {title: document.title, scroll: {x: scrollX, y: scrollY, width: root.scrollWidth, height: root.scrollHeight},
            overflowsHorizontally: root.scrollWidth > innerWidth, elements};
        },
        // Puts a field the keyboard would hide in the middle of what is left, as Safari does.
        // Returns how far the page must rise beyond where it can scroll.
        reveal(visible, rate, seconds) {
          const element = active();
          if (!editable(element)) return 0;
          let box = element.getBoundingClientRect();
          // First inside whatever scrolls around it, such as a dialog that just shrank.
          for (let node = element.parentElement ?? element.getRootNode().host; node && node !== document.body && node !== document.documentElement;
               node = node.parentElement ?? node.getRootNode().host) {
            if (node.scrollHeight <= node.clientHeight || !/auto|scroll/.test(getComputedStyle(node).overflowY)) continue;
            const around = node.getBoundingClientRect(), top = around.top + node.clientTop, bottom = top + node.clientHeight;
            if (box.top >= top && box.bottom <= bottom) continue;
            node.scrollBy({top: (box.top + box.bottom - top - bottom) / 2, behavior: 'instant'});
            box = element.getBoundingClientRect();
          }
          if (box.top >= 0 && box.bottom <= visible) return 0;
          const start = scrollY, from = box.top;
          const wanted = box.height > visible - 28 ? from - 14 : (box.top + box.bottom - visible) / 2;
          scrollBy({top: wanted, behavior: 'instant'});
          box = element.getBoundingClientRect();
          // Something fixed stays put, so leave the page behind it alone.
          if (Math.abs(from - box.top) < 1) scrollTo({top: start, behavior: 'instant'});
          const short = Math.max(0, wanted - (from - box.top)), end = scrollY;
          // The page glides there with the keyboard.
          if (end !== start && !matchMedia('(prefers-reduced-motion: reduce)').matches && document.visibilityState === 'visible') {
            const began = performance.now(), run = glide = {};
            const step = now => {
              if (run !== glide) return;
              const t = Math.max(0, now - began) / 1000, rest = t >= seconds ? 0 : (1 + rate * t) * Math.exp(-rate * t);
              scrollTo({top: end - (end - start) * rest, behavior: 'instant'});
              if (rest) requestAnimationFrame(step); else glide = null;
            };
            scrollTo({top: start, behavior: 'instant'});
            requestAnimationFrame(step);
            // Frames stop while the window is hidden.
            setTimeout(() => { if (run === glide) { glide = null; scrollTo({top: end, behavior: 'instant'}); } }, seconds * 1000 + 60);
          }
          return short;
        },
        dismiss() { active()?.blur(); report(); },
        /// Fills in a saved sign-in around the focused field.
        signIn(user, password) {
          const fields = mates(active()?.form ?? null), who = nameField(fields);
          const put = (field, text) => { field.value = text; changed(field); };
          if (who && user) put(who, user);
          for (const field of fields) if (field.type === 'password' && !fresh(field)) put(field, password);
        },
        useStrong(password) {
          for (const field of mates(active()?.form ?? null)) if (fresh(field)) { field.value = password; changed(field); }
        },
        asksPassword() { return fieldList().some(field => field.type === 'password' && !fresh(field)); },
        step(direction) {
          const fields = fieldList();
          const next = fields[fields.indexOf(active()) + direction];
          if (next) { next.focus(); report(); }
        },
        /// Swaps the word being typed for a suggestion.
        complete(word) {
          const element = active();
          if (!editable(element)) return;
          const count = before(element).match(/[\\p{L}\\p{N}'’]*$/u)[0].length;
          if (element.isContentEditable) for (let i = 0; i < count; i++) getSelection().modify('extend', 'backward', 'character');
          else element.setSelectionRange(element.selectionStart - count, element.selectionStart);
          document.execCommand('insertText', false, word + ' ');
        },
        key(key, isText) {
          const element = active();
          if (!editable(element)) throw new Error('Focus a text field before typing.');
          const press = (name, action) => {
            const options = {key: name, bubbles: true, composed: true, cancelable: true};
            if (element.dispatchEvent(new KeyboardEvent('keydown', options))) action();
            element.dispatchEvent(new KeyboardEvent('keyup', options));
          };
          const insert = text => {
            if (!document.execCommand('insertText', false, text)) throw new Error('This field did not accept text.');
          };
          if (isText && key.length > 1) { insert(key); return; }
          if (key === 'Backspace') press(key, () => document.execCommand('delete'));
          else if (key === 'Enter') press(key, () => {
            if (element.isContentEditable || element instanceof HTMLTextAreaElement) document.execCommand('insertLineBreak');
            else if (element.form) {
              element.form.requestSubmit(element.form.querySelector('button[type=submit], input[type=submit], button:not([type])') || undefined);
            }
          });
          else press(key, () => insert(key));
        }
      };
    })();
    """
}
