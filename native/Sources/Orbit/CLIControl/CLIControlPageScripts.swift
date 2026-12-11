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

    /// Shared helpers: the ref registry, visibility, roles, accessible names and redaction.
    /// Refs are monotonic per document: a ref number is never handed to another element of the
    /// same document, and a new document starts a new registry with a new generation.
    static let prelude = #"""
    const KEY = Symbol.for("circa.cli.refs");
    const registry = () => {
      let r = window[KEY];
      if (!r || r.doc !== document) {
        const generation = Math.random().toString(36).slice(2, 10) + Date.now().toString(36);
        r = { nextId: 1, generation, url: location.href, doc: document, map: new Map(), byElement: new WeakMap() };
        Object.defineProperty(window, KEY, { value: r, configurable: true, enumerable: false, writable: true });
      }
      return r;
    };
    const refFor = (r, el) => {
      let id = r.byElement.get(el);
      if (!id) {
        id = "e" + (r.nextId++);
        r.byElement.set(el, id);
        r.map.set(id, typeof WeakRef === "function" ? new WeakRef(el) : { deref: () => el });
      }
      return id;
    };
    const visible = (el) => {
      if (!el.isConnected) return false;
      const style = getComputedStyle(el);
      if (style.visibility === "hidden" || style.display === "none") return false;
      const rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    };
    const SENSITIVE = /password|passwd|passcode|passphrase|pwd|secret|\bcc-|card|cvc|cvv|\bcsc\b|\bssn\b|social.?security|one-time-code|\botp\b|\bpin\b|\biban\b/i;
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
        if (["button", "submit", "reset", "image"].includes(type)) return "button";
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
        const text = labelled.split(/\s+/).map((id) => document.getElementById(id)?.innerText || "").join(" ");
        if (clean(text)) return clean(text);
      }
      const aria = el.getAttribute("aria-label");
      if (clean(aria)) return clean(aria);
      if (el.labels && el.labels.length) {
        const text = Array.from(el.labels).map((l) => l.innerText).join(" ");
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
    const resolve = (ref, selector, expected) => {
      if (ref) {
        const id = String(ref).replace(/^@/, "");
        const r = window[KEY];
        if (!r || r.doc !== document) {
          return { error: "stale_ref", message: "Ref @" + id + " belongs to an earlier document; take a new snapshot." };
        }
        if (expected && r.generation !== expected) {
          return { error: "stale_ref", message: "Ref @" + id + " comes from another snapshot generation; take a new snapshot." };
        }
        const holder = r.map.get(id);
        const el = holder && holder.deref();
        if (!el || !el.isConnected || el.ownerDocument !== document) {
          return { error: "stale_ref", message: "Ref @" + id + " no longer exists on the page; take a new snapshot." };
        }
        return { el };
      }
      if (selector) {
        let el = null;
        try { el = document.querySelector(selector); }
        catch (error) { return { error: "invalid_params", message: "Invalid CSS selector: " + String(error && error.message || error) }; }
        if (!el) return { error: "not_found", message: "No element matches the selector." };
        return { el };
      }
      return { error: "invalid_params", message: "Give a ref or a selector." };
    };
    const describe = (el) => {
      const rect = el.getBoundingClientRect();
      const tag = el.tagName.toLowerCase();
      return {
        x: rect.left + rect.width / 2, y: rect.top + rect.height / 2, width: rect.width, height: rect.height,
        tag, role: roleOf(el), name: nameOf(el),
        isInput: tag === "input" || tag === "textarea", isSelect: tag === "select",
        isContentEditable: !!el.isContentEditable,
      };
    };
    """#

    /// Elements of the page as `@eN` refs, plus a compact agent-readable outline.
    static func snapshotScript(interactive: Bool, selector: String?, maxElements: Int, tabGeneration: String? = nil) -> String {
        let query = interactive ? interactiveSelector : interactiveSelector + "," + semanticSelector
        return """
        (() => {
        \(prelude)
          const r = registry();
          const interactiveQuery = \(literal(interactiveSelector));
          const query = \(literal(query));
          const scopeSelector = \(literal(selector));
          const limit = \(max(1, maxElements));
          let root = document;
          if (scopeSelector) {
            try { root = document.querySelector(scopeSelector); }
            catch (error) { return { error: "invalid_params", message: "Invalid CSS selector" }; }
            if (!root) return { error: "not_found", message: "No element matches the selector." };
          }
          const candidates = [];
          if (root !== document && root.matches(query)) candidates.push(root);
          candidates.push(...root.querySelectorAll(query));
          const elements = [];
          const lines = [];
          let truncated = false;
          for (const el of candidates) {
            if (!visible(el)) continue;
            if (elements.length >= limit) { truncated = true; break; }
            const isInteractive = el.matches(interactiveQuery);
            const tag = el.tagName.toLowerCase();
            const role = roleOf(el);
            const name = nameOf(el);
            if (!isInteractive && !name) continue;
            const item = { role, tag, name };
            if (isInteractive) item.ref = "@" + refFor(r, el);
            const type = el.getAttribute("type");
            if (type) item.type = type.toLowerCase();
            const value = valueOf(el);
            if (value !== null && value !== undefined) item.value = value;
            const placeholder = el.getAttribute("placeholder");
            if (placeholder) item.placeholder = clean(placeholder);
            if (tag === "a" && el.href) item.href = el.href;
            if (el.disabled || el.getAttribute("aria-disabled") === "true") item.disabled = true;
            if (typeof el.checked === "boolean" && (role === "checkbox" || role === "radio" || role === "switch")) item.checked = el.checked;
            else if (el.getAttribute("aria-checked")) item.checked = el.getAttribute("aria-checked") === "true";
            elements.push(item);
            let line = (item.ref ? "[" + item.ref + "] " : "") + role + (name ? " " + JSON.stringify(name) : "");
            if (item.value !== undefined && item.value !== "") line += " value=" + JSON.stringify(item.value);
            if (item.placeholder && !item.value) line += " placeholder=" + JSON.stringify(item.placeholder);
            if (item.checked !== undefined) line += item.checked ? " checked" : " unchecked";
            if (item.disabled) line += " disabled";
            if (item.href) line += " -> " + item.href;
            lines.push(line);
          }
          if (truncated) lines.push("… more elements omitted; narrow with a selector");
          return { url: location.href, title: document.title, generation: r.generation, truncated,
                   elements, text: lines.join("\\n") };
        })()
        """
    }

    /// Resolves a ref or selector, scrolls it into view, focuses it and returns its viewport center.
    static func resolveElementScript(ref: String?, selector: String?, expectedGeneration: String? = nil, focus: Bool = true) -> String {
        """
        (() => {
        \(prelude)
          const found = resolve(\(literal(ref)), \(literal(selector)), \(literal(expectedGeneration)));
          if (found.error) return found;
          const el = found.el;
          try { el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" }); }
          catch (_) { el.scrollIntoView(); }
          if (\(focus ? "true" : "false") && typeof el.focus === "function") { try { el.focus({ preventScroll: true }); } catch (_) {} }
          return describe(el);
        })()
        """
    }

    /// Fills a form control. With `useNativeSetter`, the value is written through the element
    /// prototype's setter and `input`/`change` are dispatched, so framework state follows. Without
    /// it, a text control is cleared, focused and selected so trusted text insertion replaces it;
    /// the result's `needsInsert` then tells the caller to insert `value` itself.
    static func prepareFillScript(ref: String?, selector: String?, value: String, useNativeSetter: Bool) -> String {
        """
        (() => {
        \(prelude)
          const found = resolve(\(literal(ref)), \(literal(selector)), null);
          if (found.error) return found;
          const el = found.el;
          const value = \(literal(value));
          const nativeSetter = \(useNativeSetter ? "true" : "false");
          try { el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" }); } catch (_) {}
          if (typeof el.focus === "function") { try { el.focus({ preventScroll: true }); } catch (_) {} }
          const fire = (type) => el.dispatchEvent(new Event(type, { bubbles: true }));
          const tag = el.tagName.toLowerCase();
          if (el.disabled || el.readOnly) return { error: "invalid_params", message: "The element is disabled or read-only." };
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
            const proto = tag === "textarea" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, "value").set;
            if (nativeSetter) {
              setter.call(el, value);
              fire("input"); fire("change");
              return { filled: true, kind: "text", needsInsert: false };
            }
            setter.call(el, "");
            fire("input");
            try { el.select(); } catch (_) {}
            return { filled: false, kind: "text", needsInsert: true };
          }
          if (el.isContentEditable) {
            const range = document.createRange();
            range.selectNodeContents(el);
            const selection = getSelection();
            selection.removeAllRanges();
            selection.addRange(range);
            if (nativeSetter) {
              if (!(document.execCommand && document.execCommand("insertText", false, value))) {
                el.textContent = value;
                el.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText", data: value }));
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
    static func readValueScript(ref: String?, selector: String?) -> String {
        """
        (() => {
        \(prelude)
          const found = resolve(\(literal(ref)), \(literal(selector)), null);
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
    static func waitCheckScript(selector: String?, text: String?) -> String {
        """
        (() => {
          const selector = \(literal(selector));
          const text = \(literal(text));
          const result = { ready: document.readyState === "complete", url: location.href, title: document.title };
          if (selector) {
            try { result.selector = !!document.querySelector(selector); }
            catch (error) { return { error: "invalid_params", message: "Invalid CSS selector" }; }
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
