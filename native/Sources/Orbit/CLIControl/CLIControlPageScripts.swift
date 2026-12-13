import BrowserCore
import Foundation

/// Self-contained page scripts for the command-line control. Each builder returns one JavaScript
/// expression (an arrow function called at once) that returns a JSON-serializable object, for
/// `BrowserCLIControlSurface.cliEvaluateJavaScript`. Arguments are embedded as JSON literals, so
/// caller text never becomes code.
enum CLIControlPageScripts {
    /// Key of the per-document ref registry on `window`.
    static let registryKey = "circa.cli.refs"

    /// Interactive elements collected by `snapshot -i`.
    static let interactiveSelector = [
        "a[href]", "button", "input", "select", "textarea", "summary",
        #"[role="button"]"#, #"[role="link"]"#, #"[role="textbox"]"#, #"[role="searchbox"]"#,
        #"[role="combobox"]"#, #"[role="listbox"]"#, #"[role="option"]"#, #"[role="checkbox"]"#,
        #"[role="radio"]"#, #"[role="switch"]"#, #"[role="tab"]"#, #"[role="menuitem"]"#,
        #"[contenteditable="true"]"#, #"[contenteditable=""]"#, #"[tabindex]:not([tabindex="-1"])"#,
    ].joined(separator: ",")

    /// Landmarks, headings and text blocks added by a full snapshot.
    static let semanticSelector = [
        "h1", "h2", "h3", "h4", "h5", "h6", "main", "nav", "header", "footer", "aside", "form",
        "dialog", "table", "label", "p", "li", "img[alt]", #"[role="heading"]"#, #"[role="dialog"]"#,
        #"[role="alert"]"#, #"[role="navigation"]"#, #"[role="main"]"#,
    ].joined(separator: ",")

    /// Deepest same-origin frame nesting a snapshot walks into.
    static let maximumFrameDepth = 4

    private static let visibility = #"""
    // Keep document order within each tree. Visit open roots iteratively and stop early for CSS lookup.
    function* matchesInTrees(root, selector) {
      const trees = [root];
      for (const tree of trees) {
        yield* tree.querySelectorAll(selector);
        if (tree.shadowRoot) trees.push(tree.shadowRoot);
        for (const host of tree.querySelectorAll("*")) if (host.shadowRoot) trees.push(host.shadowRoot);
      }
    }
    const visible = (el) => {
      if (!el.isConnected) return false;
      const style = (el.ownerDocument.defaultView || window).getComputedStyle(el);
      if (style.visibility === "hidden" || style.visibility === "collapse" || style.display === "none") return false;
      const rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    };
    """#

    /// Shared helpers: the ref registry, frames, visibility, roles, accessible names and redaction.
    /// Refs are monotonic per document: a ref number is never handed to another element of the
    /// same document, and a new document starts a new registry with a new generation. Elements of
    /// a same-origin frame get `f<k>e<n>` refs; frame `k` is numbered once per frame document, so
    /// a frame that loads another document gets a new number and its old refs turn stale.
    static let prelude = #"""
    const KEY = Symbol.for("circa.cli.refs");
    const weak = (value) => typeof WeakRef === "function" ? new WeakRef(value) : { deref: () => value };
    const registry = () => {
      let r = window[KEY];
      if (!r || r.doc !== document) {
        const generation = Math.random().toString(36).slice(2, 10) + Date.now().toString(36);
        r = { nextFrame: 1, generation, url: location.href, doc: document, map: new Map(), byElement: new WeakMap(),
              frames: new Map(), frameByHost: new WeakMap() };
        Object.defineProperty(window, KEY, { value: r, configurable: true, enumerable: false, writable: true });
      }
      return r;
    };
    // A frame's document, or null when the frame is cross-origin (null or SecurityError).
    const frameDocument = (host) => {
      try { return host.contentDocument || null; } catch (_) { return null; }
    };
    const frameFor = (r, host, doc) => {
      let frame = r.frameByHost.get(host);
      if (!frame || frame.doc !== doc) {
        frame = { id: "f" + (r.nextFrame++), doc, host: weak(host) };
        r.frameByHost.set(host, frame);
        r.frames.set(frame.id, frame);
      }
      return frame;
    };
    const refFor = (r, el, frame, nextIDs, firstID) => {
      let id = r.byElement.get(el);
      if (!id) {
        const owner = frame || r;
        const next = nextIDs.get(owner) ?? firstID;
        nextIDs.set(owner, next + 1);
        id = (frame ? frame.id : "") + "e" + next;
        r.byElement.set(el, id);
        r.map.set(id, weak(el));
      }
      return id;
    };
    const viewOf = (el) => (el.ownerDocument && el.ownerDocument.defaultView) || window;
    // Host frame elements from the element's document up to the top document, innermost first;
    // null when a frame of the chain was removed or navigated away.
    const frameChain = (el) => {
      const chain = [];
      let doc = el.ownerDocument;
      while (doc && doc !== document) {
        const view = doc.defaultView;
        const host = view && view.frameElement;
        if (!host || !host.isConnected || frameDocument(host) !== doc) return null;
        chain.push(host);
        doc = host.ownerDocument;
      }
      return doc === document ? chain : null;
    };
    \#(visibility)
    const SENSITIVE = /password|passwd|passcode|passphrase|pwd|secret|(?:^|[^a-z])cc(?:[-_. ]|num|name|exp|csc|type|$)|card|cvc|cvv|(?:^|[^a-z])csc(?:[^a-z]|$)|security.?code|\bssn\b|social.?security|one.?time.?(?:code|pass)|otp(?:[^a-z]|code|input|field|value|$)|(?:mfa|2fa|two.?factor|verification|auth).?code|\bpin\b|\biban\b/i;
    const sensitive = (el) => {
      const tag = el.tagName.toLowerCase();
      if (tag !== "input" && tag !== "textarea") return false;
      if ((el.getAttribute("type") || "").toLowerCase() === "password") return true;
      const hints = ["autocomplete", "name", "id", "aria-label", "placeholder"]
        .map((a) => el.getAttribute(a) || "").join(" ");
      return SENSITIVE.test(hints);
    };
    const roleOf = (el) => {
      const explicit = el.getAttribute("role");
      if (explicit) return explicit.split(/\s+/)[0];
      const tag = el.tagName.toLowerCase();
      const type = (el.getAttribute("type") || "text").toLowerCase();
      if (tag === "a") return el.hasAttribute("href") ? "link" : "generic";
      if (tag === "button" || tag === "summary") return "button";
      if (tag === "select") return el.multiple ? "listbox" : "combobox";
      if (tag === "textarea") return "textbox";
      if (tag === "input") {
        if (["button", "submit", "reset", "image", "file"].includes(type)) return "button";
        if (type === "checkbox") return "checkbox";
        if (type === "radio") return "radio";
        if (type === "range") return "slider";
        if (type === "search") return "searchbox";
        return "textbox";
      }
      if (/^h[1-6]$/.test(tag)) return "heading";
      if (tag === "img") return "img";
      if (tag === "nav") return "navigation";
      if (tag === "main") return "main";
      if (tag === "header") return "banner";
      if (tag === "footer") return "contentinfo";
      if (tag === "aside") return "complementary";
      if (tag === "form") return "form";
      if (tag === "dialog") return "dialog";
      if (tag === "table") return "table";
      if (tag === "li") return "listitem";
      if (tag === "label") return "label";
      if (tag === "p") return "paragraph";
      if (el.isContentEditable) return "textbox";
      return "generic";
    };
    const clean = (s, max) => (s || "").replace(/\s+/g, " ").trim().slice(0, max || 120);
    const nameOf = (el) => {
      const labelled = el.getAttribute("aria-labelledby");
      if (labelled) {
        const text = labelled.split(/\s+/).map((id) => el.getRootNode().getElementById(id)?.textContent || "").join(" ");
        if (clean(text)) return clean(text);
      }
      const aria = el.getAttribute("aria-label");
      if (clean(aria)) return clean(aria);
      if (el.labels && el.labels.length) {
        const text = Array.from(el.labels).map((label) => {
          if (!label.contains(el)) return label.innerText;
          const copy = label.cloneNode(true);
          copy.querySelectorAll("input,textarea,select,button").forEach(control => control.remove());
          return copy.textContent;
        }).join(" ");
        if (clean(text)) return clean(text);
      }
      const tag = el.tagName.toLowerCase();
      if (tag === "img") return clean(el.getAttribute("alt"));
      if (tag === "input" && ["button", "submit", "reset"].includes((el.type || "").toLowerCase())) return clean(el.value);
      if (tag !== "input" && tag !== "textarea" && tag !== "select") {
        const text = clean(el.innerText || el.textContent);
        if (text) return text;
      }
      return clean(el.getAttribute("title") || el.getAttribute("placeholder") || el.getAttribute("alt"));
    };
    const valueOf = (el) => {
      const tag = el.tagName.toLowerCase();
      if (sensitive(el)) return el.value ? "••••" : "";
      if (tag === "select") {
        const option = el.selectedOptions && el.selectedOptions[0];
        return option ? clean(option.textContent, 200) : "";
      }
      if (tag === "input" || tag === "textarea") {
        const type = (el.type || "").toLowerCase();
        if (["checkbox", "radio", "button", "submit", "reset", "image", "file"].includes(type)) return null;
        return String(el.value || "").slice(0, 200);
      }
      if (el.isContentEditable) return clean(el.innerText, 200);
      return null;
    };
    const disabled = el => {
      for (let node = el; node; node = node.getRootNode().host) {
        if (node.matches(":disabled") || node.closest('[inert],[aria-disabled="true"]')) return true;
      }
      return false;
    };
    const focused = found => [found.el, ...found.chain].every(node => node.getRootNode().activeElement === node);
    const lostFocus = { error: "not_found", message: "The element did not keep focus." };
    const resolve = (ref, selector, expected, strict) => {
      if (ref) {
        const id = String(ref).replace(/^@/, "");
        const parsed = /^(f\d+)?e\d+$/.exec(id);
        if (!parsed) return { error: "invalid_params", message: "Refs look like @e3, or @f1e2 inside a frame." };
        const r = window[KEY];
        if (!r || r.doc !== document) {
          return { error: "stale_ref", message: "Ref @" + id + " belongs to an earlier document; take a new snapshot." };
        }
        if (expected && r.generation !== expected) {
          return { error: "stale_ref", message: "Ref @" + id + " comes from another snapshot generation; take a new snapshot." };
        }
        const gone = { error: "stale_ref", message: "Ref @" + id + " no longer exists on the page; take a new snapshot." };
        const holder = r.map.get(id);
        const el = holder && holder.deref();
        if (!el || !el.isConnected) return gone;
        if (parsed[1]) {
          const frame = r.frames.get(parsed[1]);
          const host = frame && frame.host.deref();
          if (!host || !host.isConnected || el.ownerDocument !== frame.doc || frameDocument(host) !== frame.doc) return gone;
          const chain = frameChain(el);
          if (!chain || chain[0] !== host) return gone;
          return { el, frame: parsed[1], chain };
        }
        if (el.ownerDocument !== document) return gone;
        return { el, chain: [] };
      }
      if (selector) {
        let el = null;
        try {
          const matches = matchesInTrees(document, selector);
          el = matches.next().value;
          if (strict && !matches.next().done) return { error: "invalid_params", message: "More than one element matches." };
        }
        catch (error) { return { error: "invalid_params", message: "Invalid CSS selector: " + String(error && error.message || error) }; }
        if (!el) return { error: "not_found", message: "No element matches the selector." };
        return { el, chain: [] };
      }
      return { error: "invalid_params", message: "Give a ref or a selector." };
    };
    // Scrolls the element into view in its own document, then each host frame in its parent.
    const reveal = (found) => {
      const el = found.el;
      try { el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" }); }
      catch (_) { el.scrollIntoView(); }
      for (const host of found.chain) {
        try { host.scrollIntoView({ block: "nearest", inline: "nearest", behavior: "instant" }); } catch (_) {}
      }
    };
    // Transform point and size into the enclosing viewport, including scaled iframe borders and padding.
    const project = (host, point) => {
      const box = host.getBoundingClientRect();
      const style = viewOf(host).getComputedStyle(host);
      const sx = box.width / (host.offsetWidth || box.width);
      const sy = box.height / (host.offsetHeight || box.height);
      return {
        x: box.left + sx * (host.clientLeft + (parseFloat(style.paddingLeft) || 0) + point.x),
        y: box.top + sy * (host.clientTop + (parseFloat(style.paddingTop) || 0) + point.y),
        width: point.width * sx, height: point.height * sy,
      };
    };
    const position = (el) => {
      const rect = el.getBoundingClientRect();
      return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2, width: rect.width, height: rect.height };
    };
    const describe = (found) => {
      const el = found.el;
      let point = position(el);
      for (const host of found.chain) point = project(host, point);
      const tag = el.tagName.toLowerCase();
      const result = {
        ...point,
        tag, role: roleOf(el), name: nameOf(el),
        isInput: tag === "input" || tag === "textarea", isSelect: tag === "select",
        isContentEditable: !!el.isContentEditable,
      };
      if (found.frame) result.frame = found.frame;
      return result;
    };
    """#

    /// Elements of the page as `@eN` refs, plus a compact agent-readable outline.
    static let registerAccessibleNode = """
    function(candidate) {
      if (this.nodeType !== 1 || !this.isConnected) return null;
      const window = this.ownerDocument.defaultView.top;
      let document;
      try { document = window.document; } catch (_) { return null; }
      \(prelude)
      const chain = frameChain(this);
      if (!chain || chain.length > \(maximumFrameDepth)) return null;
      for (const element of [this, ...chain]) {
        if (!visible(element)) return null;
        for (let root = element.getRootNode(); root.host; root = root.host.getRootNode()) {
          if (root.mode !== "open") return null;
        }
      }
      const r = registry();
      const frame = chain.length ? frameFor(r, chain[0], this.ownerDocument) : null;
      return { ref: "@" + refFor(r, this, frame, new Map(), candidate),
               frame: frame?.id, generation: r.generation };
    }
    """

    static func snapshotScript(interactive: Bool, selector: String?, maxElements: Int, firstElementID: Int, role: String? = nil, name: String? = nil) -> String {
        let query = interactive ? interactiveSelector : interactiveSelector + "," + semanticSelector
        return """
        (() => {
        \(prelude)
          const r = registry();
          const interactiveQuery = \(literal(interactiveSelector));
          const wanted = \(literal(role)), label = \(literal(name));
          const query = \(literal(query)) + (wanted ? ",[role]" : "");
          const scopeSelector = \(literal(selector));
          const limit = \(max(1, maxElements));
          let root = document;
          if (scopeSelector) {
            try { root = matchesInTrees(document, scopeSelector).next().value; }
            catch (error) { return { error: "invalid_params", message: "Invalid CSS selector" }; }
            if (!root) return { error: "not_found", message: "No element matches the selector." };
          }
          const maxDepth = \(maximumFrameDepth);
          const nextIDs = new Map();
          const elements = [];
          const lines = [];
          let truncated = false;
          // Origin and path only: a frame address may carry tokens in its query or fragment.
          const shortSource = (host) => {
            const raw = host.getAttribute("src") || (host.hasAttribute("srcdoc") ? "about:srcdoc" : "");
            if (!raw) return "";
            try {
              const url = new URL(raw, host.ownerDocument.baseURI);
              return url.protocol === "about:" || url.origin === "null" ? url.protocol + url.pathname : url.origin + url.pathname;
            } catch (_) { return ""; }
          };
          // Walks one document scope in order and descends into same-origin frames.
          const walk = (scope, frame, depth) => {
            const indent = "  ".repeat(depth);
            const candidates = [];
            if (scope.nodeType === 1 && scope.matches(query + ",iframe,frame")) candidates.push(scope);
            for (const el of (function* () { yield* candidates; yield* matchesInTrees(scope, query + ",iframe,frame"); })()) {
              if (truncated) return;
              if (!visible(el)) continue;
              const tag = el.tagName.toLowerCase();
              if (tag === "iframe" || tag === "frame") {
                const doc = frameDocument(el);
                if (!doc) {
                  if (wanted) continue;
                  if (elements.length >= limit) { truncated = true; return; }
                  const src = shortSource(el);
                  const item = { role: "iframe", tag, name: "", crossOrigin: true };
                  if (src) item.src = src;
                  if (frame) item.frame = frame.id;
                  elements.push(item);
                  lines.push(indent + "[iframe cross-origin" + (src ? " src=" + JSON.stringify(src) : "") + "]");
                  continue;
                }
                if (depth >= maxDepth) {
                  if (!wanted) lines.push(indent + "[iframe nested too deeply; not listed]");
                  continue;
                }
                const inner = frameFor(r, el, doc);
                const title = clean(el.getAttribute("title") || el.getAttribute("name") || doc.title);
                if (!wanted) lines.push(indent + "iframe " + inner.id + (title ? " " + JSON.stringify(title) : ""));
                walk(doc, inner, depth + 1);
                continue;
              }
              const isInteractive = el.matches(interactiveQuery);
              const role = roleOf(el);
              const name = nameOf(el);
              if (wanted && (role.toLowerCase() !== wanted.toLowerCase() ||
                  (label !== null && name.toLowerCase() !== label.toLowerCase()))) continue;
              if (!wanted && !isInteractive && !name) continue;
              if (elements.length >= limit) { truncated = true; return; }
              const item = { role, tag, name };
              if (wanted || isInteractive) item.ref = "@" + refFor(r, el, frame, nextIDs, \(firstElementID));
              if (frame) item.frame = frame.id;
              const type = el.getAttribute("type");
              if (type) item.type = type.toLowerCase();
              if (tag === "input" && item.type === "file") {
                const accept = clean(el.getAttribute("accept"));
                if (accept) item.accept = accept;
                if (el.multiple) item.multiple = true;
              }
              const value = valueOf(el);
              if (value !== null && value !== undefined) item.value = value;
              const placeholder = el.getAttribute("placeholder");
              if (placeholder) item.placeholder = clean(placeholder);
              if (tag === "a" && el.href) item.href = el.href;
              if (disabled(el)) item.disabled = true;
              if (typeof el.checked === "boolean" && (role === "checkbox" || role === "radio" || role === "switch")) item.checked = el.checked;
              else if (el.getAttribute("aria-checked")) item.checked = el.getAttribute("aria-checked") === "true";
              elements.push(item);
              let line = indent + (item.ref ? "[" + item.ref + "] " : "") + role + (name ? " " + JSON.stringify(name) : "");
              if (tag === "input" && item.type === "file") line += " type=file";
              if (item.accept) line += " accept=" + JSON.stringify(item.accept);
              if (item.multiple) line += " multiple";
              if (item.value !== undefined && item.value !== "") line += " value=" + JSON.stringify(item.value);
              if (item.placeholder && !item.value) line += " placeholder=" + JSON.stringify(item.placeholder);
              if (item.checked !== undefined) line += item.checked ? " checked" : " unchecked";
              if (item.disabled) line += " disabled";
              if (item.href) line += " -> " + item.href;
              lines.push(line);
            }
          };
          walk(root, null, 0);
          if (truncated) lines.push("… more elements omitted; narrow with a selector");
          return { url: location.href, title: document.title, generation: r.generation, truncated,
                   elements, text: lines.join("\\n") };
        })()
        """
    }

    /// Resolves a ref or selector, scrolls it (and any host frame) into view, focuses it and returns
    /// its center in top-level viewport coordinates, frame offsets included.
    static func resolveElementScript(ref: String?, selector: String?, expectedGeneration: String? = nil, focus: Bool = true, requireFocus: Bool = false, strict: Bool = false, click: Bool = false,
                                     probeID: Int? = nil, writing: Bool = false) -> String {
        """
        (() => {
        \(prelude)
          const found = resolve(\(literal(ref)), \(literal(selector)), \(literal(expectedGeneration)), \(strict));
          if (found.error) return found;
          const el = found.el;
          reveal(found);
          const probe = \(probeID ?? 0);
          if (probe || \(click)) {
            const blocked = message => ({ error: "not_found", message });
            if (\(writing) && el.tagName === "INPUT" && (el.type === "hidden" || el.type === "file"))
              return { error: "invalid_params", message: "Hidden and file inputs cannot be filled." };
            if (\(writing) && (el.readOnly || el.getAttribute("aria-readonly") === "true")) return blocked("The element is read-only.");
            let point = position(el);
            for (const target of [el, ...found.chain]) {
              if (!visible(target)) return blocked("The element is hidden.");
              if (disabled(target)) return blocked("The element is disabled.");
              for (let ancestor = target; ancestor; ancestor = ancestor.parentElement || ancestor.getRootNode().host) {
                if (viewOf(ancestor).getComputedStyle(ancestor).opacity === "0") return blocked("The element is hidden.");
                if (ancestor.getAnimations?.().some(a => a.playState === "running" &&
                    Number.isFinite(a.effect?.getComputedTiming().endTime) &&
                    a.effect.getKeyframes().some(k => ["transform","translate","scale","rotate","width","height","left","top","opacity"]
                      .some(key => key in k)))) return blocked("The element is animating.");
              }
              if (!\(click)) continue;
              let node = target;
              while (node) {
                const tree = node.getRootNode();
                const hit = tree.elementFromPoint(point.x, point.y);
                if (!hit || !node.contains(hit)) return blocked("The element is covered.");
                node = tree.host;
              }
              const host = target.ownerDocument.defaultView.frameElement;
              if (host) point = project(host, point);
            }
            if (probe) {
              const r = registry();
              const frame = found.frame ? r.frames.get(found.frame) : null;
              const ref = "@" + refFor(r, el, frame, new Map(), probe);
              return { ...describe(found), ref, generation: r.generation };
            }
          }
          if (\(focus ? "true" : "false") && typeof el.focus === "function") { try { el.focus({ preventScroll: true }); } catch (_) {} }
          if (\(requireFocus) && (!focused(found) || disabled(el))) return lostFocus;
          return describe(found);
        })()
        """
    }

    /// Recheck both endpoints together after scrolling and hover. Native pointer
    /// drags and HTML drag events must never be dispatched for the same gesture.
    static func dragScript(source: String, destination: String, generation: String) -> String {
        """
        (() => {
        \(prelude)
          const start = resolve(\(literal(source)), null, \(literal(generation)), true);
          const end = resolve(\(literal(destination)), null, \(literal(generation)), true);
          if (start.error) return start;
          if (end.error) return end;
          if (start.el === end.el || start.el.ownerDocument !== end.el.ownerDocument)
            return {error:"invalid_params", message:"Choose two distinct targets in the same document."};
          for (const found of [start, end]) {
            let p = position(found.el);
            for (const el of [found.el, ...found.chain]) {
              if (disabled(el) || !visible(el))
                return {error:"not_found", message:"The element is hidden, disabled or covered."};
              for (let node = el; node; node = node.getRootNode().host) {
                const hit = node.getRootNode().elementFromPoint(p.x, p.y);
                if (!hit || !node.contains(hit))
                  return {error:"not_found", message:"Keep both drag targets visible and unobstructed."};
              }
              const frame = viewOf(el).frameElement;
              if (frame) p = project(frame, p);
            }
          }
          const a = describe(start), b = describe(end);
          if (!start.el.draggable) return {mode:"pointer", x:a.x, y:a.y, toX:b.x, toY:b.y};
          const view = viewOf(start.el);
          const transfer = new view.DataTransfer();
          const fire = (el, type) => {
            const point = position(el);
            return el.dispatchEvent(new view.DragEvent(type, {
              view, dataTransfer: transfer, clientX:point.x, clientY:point.y,
              bubbles:true, cancelable:true, composed:true, buttons:type === "drop" || type === "dragend" ? 0 : 1
            }));
          };
          const rejected = {error:"invalid_params", message:"The page rejected the drag or drop."};
          if (!fire(start.el, "dragstart")) return rejected;
          try {
            fire(start.el, "drag");
            fire(end.el, "dragenter");
            if (fire(end.el, "dragover") || !end.el.isConnected) {
              fire(end.el, "dragleave");
              return rejected;
            }
            fire(end.el, "drop");
            return {mode:"html", dragged:true};
          } finally { fire(start.el, "dragend"); }
        })()
        """
    }

    /// The frame receives only a server-generated operation. Check the web
    /// origin at the operation itself in addition to CEF's frame URL checks.
    static func frameScript(origin: String, action: String, ref: String?, selector: String?, generation: String?,
                            value: String?, interactive: Bool, firstID: Int) -> String {
        let script: String
        if action == "snapshot" {
            script = snapshotScript(interactive: interactive, selector: nil, maxElements: 500, firstElementID: firstID)
        } else {
            let probe = resolveElementScript(ref: ref, selector: selector, expectedGeneration: generation,
                focus: false, strict: true, click: true, probeID: firstID, writing: action == "fill")
            let perform: String
            if action == "fill" {
                perform = prepareFillScript(ref: ref, selector: selector, value: value ?? "",
                    useNativeSetter: true, strict: true, expectedGeneration: generation)
            } else {
                perform = """
                (() => {
                \(prelude)
                  const found = resolve(target.ref, null, target.generation, true);
                  if (found.error) return found;
                  if (typeof found.el.click !== "function") return {error:"invalid_params", message:"The control cannot be clicked."};
                  found.el.click();
                  return {clicked:true};
                })()
                """
            }
            script = """
            (() => {
              const target = \(probe);
              if (target.error) return target;
              return \(perform);
            })()
            """
        }
        return """
        (() => {
          const {protocol, hostname, port} = location;
          if (window === window.top || self.origin !== location.origin ||
              protocol + "//" + hostname + ":" + (port || (protocol === "https:" ? "443" : "80")) !== \(literal(origin)))
            return JSON.stringify({error:"invalid_params", message:"The page origin changed."});
          return JSON.stringify(\(script));
        })()
        """
    }

    /// Deliver only explicitly supplied bytes. The browser never opens a peer-supplied path.
    static func attachFiles(ref: String?, selector: String?, generation: String?, origin: String,
                            files: [(name: String, data: String)]) -> String {
        let items = files.map { "[\(literal($0.name)),\(literal($0.data))]" }.joined(separator: ",")
        return """
        (() => {
        \(prelude)
          const found = resolve(\(literal(ref)), \(literal(selector)), \(literal(generation)), true);
          if (found.error) return found;
          const el = found.el, view = viewOf(el);
          const { protocol, hostname, port } = view.location;
          if (protocol + "//" + hostname + ":" + (port || (protocol === "https:" ? "443" : "80")) !== \(literal(origin)))
            return {error:"invalid_params", message:"The page origin changed."};
          if (el.tagName !== "INPUT" || el.type !== "file" || el.webkitdirectory || disabled(el))
            return {error:"invalid_params", message:"Choose an enabled file input."};
          const items = [\(items)];
          if (items.length > 1 && !el.multiple)
            return {error:"invalid_params", message:"This file input accepts only one file."};
          const types = {txt:"text/plain",csv:"text/csv",json:"application/json",pdf:"application/pdf",
                         png:"image/png",jpg:"image/jpeg",jpeg:"image/jpeg",webp:"image/webp"};
          const transfer = new view.DataTransfer();
          const files = items.map(([name, data]) => {
            const type = types[name.split(".").pop().toLowerCase()] || "application/octet-stream";
            const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0));
            return new view.File([bytes], name, {type});
          });
          for (const file of files) transfer.items.add(file);
          el.files = transfer.files;
          if (el.files.length !== files.length || files.some((file, i) =>
              file.size !== el.files[i].size || file.name !== el.files[i].name))
            return {error:"invalid_params", message:"The file input rejected the attachment."};
          for (const event of ["input", "change"]) el.dispatchEvent(new view.Event(event, {bubbles:true}));
          return {attached:true};
        })()
        """
    }

    /// Fills a form control. With `useNativeSetter`, the value is written through the element
    /// prototype's setter and `input`/`change` are dispatched, so framework state follows. Without
    /// it, a text control is cleared, focused and selected so trusted text insertion replaces it;
    /// the result's `needsInsert` then tells the caller to insert `value` itself.
    static func prepareFillScript(ref: String?, selector: String?, value: String, useNativeSetter: Bool, strict: Bool = false, expectedGeneration: String? = nil) -> String {
        """
        (() => {
        \(prelude)
          const found = resolve(\(literal(ref)), \(literal(selector)), \(literal(expectedGeneration)), \(strict));
          if (found.error) return found;
          const el = found.el;
          const value = \(literal(value));
          const nativeSetter = \(useNativeSetter ? "true" : "false");
          // Constructors and prototypes of the element's own frame.
          const view = viewOf(el);
          const doc = el.ownerDocument;
          if (disabled(el) || el.readOnly) return { error: "invalid_params", message: "The element is disabled or read-only." };
          reveal(found);
          if (typeof el.focus === "function") { try { el.focus({ preventScroll: true }); } catch (_) {} }
          const fire = (type) => el.dispatchEvent(new view.Event(type, { bubbles: true }));
          const tag = el.tagName.toLowerCase();
          if (!nativeSetter && !focused(found)) return lostFocus;
          if (tag === "select") {
            const wanted = String(value);
            const options = Array.from(el.options);
            const option = options.find((o) => o.value === wanted) ||
              options.find((o) => clean(o.textContent, 500) === clean(wanted, 500)) ||
              options.find((o) => clean(o.textContent, 500).toLowerCase() === clean(wanted, 500).toLowerCase());
            if (!option) return { error: "not_found", message: "No option matches the value." };
            el.value = option.value;
            option.selected = true;
            fire("input"); fire("change");
            return { filled: true, kind: "select", needsInsert: false };
          }
          const type = (el.type || "").toLowerCase();
          if (tag === "input" && (type === "checkbox" || type === "radio")) {
            const want = !/^(false|0|off|no|unchecked)$/i.test(String(value).trim());
            if (el.checked !== want) el.click();
            return { filled: true, kind: type, needsInsert: false, checked: el.checked };
          }
          if (tag === "input" || tag === "textarea") {
            const proto = tag === "textarea" ? view.HTMLTextAreaElement.prototype : view.HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, "value").set;
            const constrained = tag === "input" && ["number","date","month","week","time","datetime-local","range","color"].includes(type);
            if (nativeSetter || constrained) {
              // Let the same native setter validate on a detached control before
              // touching the live value or dispatching page events.
              const rejected = { error: "invalid_params", message: "The control rejected the value." };
              if (constrained) {
                const probe = el.cloneNode(false);
                setter.call(probe, value);
                if (probe.value !== value) return rejected;
              }
              const previous = el.value;
              setter.call(el, value);
              if (el.value !== value) { setter.call(el, previous); return rejected; }
              fire("input"); fire("change");
              if (el.value !== value) return rejected;
              return { filled: true, kind: "text", needsInsert: false };
            }
            setter.call(el, "");
            fire("input");
            try { el.select(); } catch (_) {}
            if (!focused(found)) return lostFocus;
            return { filled: false, kind: "text", needsInsert: true };
          }
          if (el.isContentEditable) {
            const range = doc.createRange();
            range.selectNodeContents(el);
            const selection = view.getSelection();
            selection.removeAllRanges();
            selection.addRange(range);
            if (nativeSetter) {
              if (!(doc.execCommand && doc.execCommand("insertText", false, value))) {
                el.textContent = value;
                el.dispatchEvent(new view.InputEvent("input", { bubbles: true, inputType: "insertText", data: value }));
              }
              return { filled: true, kind: "contenteditable", needsInsert: false };
            }
            return { filled: false, kind: "contenteditable", needsInsert: true };
          }
          return { error: "invalid_params", message: "The element is not a form control or editable region." };
        })()
        """
    }

    /// The current value of a form control, unredacted, for the fill check only; never returned
    /// to the client.
    static func readValueScript(ref: String?, selector: String?, strict: Bool = false, expectedGeneration: String? = nil) -> String {
        """
        (() => {
        \(prelude)
          const found = resolve(\(literal(ref)), \(literal(selector)), \(literal(expectedGeneration)), \(strict));
          if (found.error) return found;
          const el = found.el;
          if ("value" in el && el.tagName.toLowerCase() !== "select") return { value: String(el.value) };
          if (el.isContentEditable) return { value: el.innerText };
          return { value: null };
        })()
        """
    }

    /// Whether the wait condition holds: the document finished loading, a selector matches, or
    /// the page text contains `text`. Every given condition must hold.
    static func inspectScript(ref: String?, selector: String?, generation: String?, property: String) -> String {
        """
        (() => {
        \(prelude)
          const found = resolve(\(literal(ref)), \(literal(selector)), \(literal(generation)), true);
          if (found.error) return found;
          const el = found.el;
          switch (\(literal(property))) {
            case "name": return { value: nameOf(el) };
            case "role": return { value: roleOf(el) };
            case "text": return { value: sensitive(el) ? valueOf(el) : (el.innerText ?? el.textContent ?? "").slice(0, 12000) };
            case "value": return { value: valueOf(el) };
            case "visible": return { value: visible(el) && found.chain.every(visible) };
            case "enabled": return { value: !disabled(el) };
            case "checked": return { value: el.checked === true || el.getAttribute("aria-checked") === "true" };
            case "editable": return { value: !disabled(el) && !el.readOnly && (el.isContentEditable ||
              el.matches("textarea,select") || (el.tagName === "INPUT" &&
                !["hidden","button","submit","reset","image","file","checkbox","radio"].includes(el.type))) };
          }
        })()
        """
    }

    static func waitCheckScript(selector: String?, text: String?, state: CLIControlSelectorState = .attached) -> String {
        """
        (() => {
          \(visibility)
          const state = \(literal(state.rawValue));
          const selector = \(literal(selector));
          const text = \(literal(text));
          const result = { ready: document.readyState === "complete", url: location.href, title: document.title };
          if (selector) {
            let el;
            try { el = matchesInTrees(document, selector).next().value; }
            catch (error) { return { error: "invalid_params", message: "Invalid CSS selector" }; }
            switch (state) {
              case "attached": result.selector = !!el; break;
              case "detached": result.selector = !el; break;
              case "visible": result.selector = !!el && visible(el); break;
              case "hidden": result.selector = !el || !visible(el); break;
            }
          }
          if (text) result.text = !!(document.body && document.body.innerText.includes(text));
          return result;
        })()
        """
    }

    /// A JavaScript literal of `value` (a JSON string, or `null`). U+2028/U+2029 are escaped
    /// for engines that predate them being legal in string literals.
    static func literal(_ value: String?) -> String {
        guard let value else { return "null" }
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}
