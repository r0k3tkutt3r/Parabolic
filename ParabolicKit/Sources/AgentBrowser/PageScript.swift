import Foundation
import ParabolicKit

/// What one document says of itself.
struct FrameContent: Decodable {
    let id: String
    let text: String
    /// How many elements of a snapshot are its own.
    let count: Int
    let address: String
    private let origin: String
    let isVisible: Bool

    init?(_ json: String) {
        guard let content = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else { return nil }
        self = content
    }

    /// Where it's from. One without an address of its own, such as `about:srcdoc`, has its page's origin,
    /// or none in a sandbox.
    var site: URL? { [address, origin].compactMap { URL(string: $0) }.first { WebSite($0) != nil } }
}

/// What runs in the page for the browser tools, in a content world of its own: the page can't see
/// or change it. `refs` holds the elements of the last snapshot, so it dies with the page.
enum PageScript {
    static let library = #"""
    if (!globalThis.parabolic) {
      const MAX = 400;
      const squash = s => (s ?? '').replace(/\s+/g, ' ').trim();
      const clip = (s, n = 100) => s.length > n ? s.slice(0, n - 1) + '…' : s;
      const INTERACTIVE = 'a[href], button, input:not([type=hidden]), textarea, select, summary, [contenteditable=""], '
        + '[contenteditable=true], [contenteditable=plaintext-only], [onclick], [role=button], [role=link], [role=checkbox], '
        + '[role=radio], [role=switch], [role=tab], [role=menuitem], [role=menuitemcheckbox], [role=menuitemradio], '
        + '[role=option], [role=combobox], [role=textbox], [role=searchbox], [role=slider], [role=treeitem]';
      // Numbers go on from one frame to the next, so this one's start after `before`.
      let refs = [], before = 0;
      const id = crypto.getRandomValues(new Uint32Array(2)).join('-');

      const visible = el => el.checkVisibility({ visibilityProperty: true, opacityProperty: false })
        && el.getClientRects().length > 0;

      // Styled checkboxes hide the real one and show only its label.
      const shown = el => visible(el) ? el
        : ['checkbox', 'radio'].includes(el.type) ? [...(el.labels ?? [])].find(visible) : undefined;

      const role = el => {
        const given = el.getAttribute('role');
        if (given) return given;
        switch (el.localName) {
          case 'a': return 'link';
          case 'select': return 'menu';
          case 'textarea': return 'textbox';
          case 'summary': case 'button': return 'button';
          case 'input': switch (el.type) {
            case 'button': case 'submit': case 'reset': case 'image': return 'button';
            case 'checkbox': case 'radio': case 'file': return el.type;
            case 'range': return 'slider';
            case 'text': return 'textbox';
            default: return el.type;
          }
          default: return el.isContentEditable ? 'textbox' : 'clickable';
        }
      };

      const label = el => {
        const named = (el.getAttribute('aria-labelledby') ?? '').split(/\s+/).filter(Boolean)
          .map(id => el.getRootNode().getElementById?.(id)?.textContent ?? '').join(' ');
        const isButton = el.localName === 'input' && ['button', 'submit', 'reset'].includes(el.type);
        const candidates = [named, el.getAttribute('aria-label'),
          [...(el.labels ?? [])].map(l => l.innerText).join(' '),
          isButton ? el.value || el.type : '',
          ['input', 'select', 'textarea'].includes(el.localName) || el.isContentEditable ? '' : el.innerText,
          el.getAttribute('placeholder'), el.getAttribute('title'), el.getAttribute('alt'),
          el.querySelector?.('img[alt]')?.alt, el.querySelector?.('svg title')?.textContent,
          el.getAttribute('name'), el.localName === 'a' ? el.getAttribute('href') : ''];
        return clip(candidates.map(squash).find(Boolean) ?? '');
      };

      const state = el => {
        const notes = [];
        if (el.localName === 'select') {
          const options = [...el.options].map(o => squash(o.label));
          notes.push('is ' + JSON.stringify(squash(el.selectedOptions[0]?.label)),
                     'options ' + options.slice(0, 20).map(o => JSON.stringify(o)).join(', ') + (options.length > 20 ? ', …' : ''));
        } else if (el.type === 'password') {
          if (el.value) notes.push('filled');
        } else if (el.type === 'checkbox' || el.type === 'radio') {
          if (el.checked) notes.push('checked');
        } else if (['input', 'textarea'].includes(el.localName) && role(el) !== 'button' && el.value) {
          notes.push('holds ' + JSON.stringify(clip(el.value)));
        } else if (el.isContentEditable && squash(el.innerText)) {
          notes.push('holds ' + JSON.stringify(clip(squash(el.innerText))));
        }
        for (const name of ['checked', 'selected', 'expanded'])
          if (el.getAttribute('aria-' + name) === 'true') notes.push(name);
        if (el.matches(':disabled') || el.getAttribute('aria-disabled') === 'true') notes.push('disabled');
        return notes.length ? ` (${notes.join('; ')})` : '';
      };

      const element = ref => {
        const el = refs[ref - before - 1];
        if (!el) throw new Error(`There is no element [${ref}] on this page. Take a new browser_snapshot.`);
        if (!el.isConnected) throw new Error(`Element [${ref}] is gone from the page. Take a new browser_snapshot.`);
        if (el.matches(':disabled')) throw new Error(`Element [${ref}] is disabled.`);
        return el;
      };
      const describe = el => `${role(el)} ${JSON.stringify(label(el))}`;

      const press = (el, key) => {
        const options = { key, code: key, keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true };
        const goOn = el.dispatchEvent(new KeyboardEvent('keydown', options)) && el.dispatchEvent(new KeyboardEvent('keypress', options));
        el.dispatchEvent(new KeyboardEvent('keyup', options));
        return goOn;
      };

      globalThis.parabolic = {
        read: () => document.body?.innerText?.trim() ?? document.documentElement?.textContent?.trim() ?? '',

        // Told by the document itself, along with its text, so the two can't be of different pages.
        frame: (text, count = 0) => JSON.stringify({
          id, text, count, address: location.href, origin: self.origin, isVisible: innerWidth > 1 && innerHeight > 1 }),

        snapshot(first) {
          const lines = [];
          let left = 0;
          refs = [];
          before = first;
          const walk = root => {
            for (const el of root.querySelectorAll('*')) {
              if (el.shadowRoot) walk(el.shadowRoot);
              if (!el.matches(INTERACTIVE) || !shown(el)) continue;
              if (refs.length === MAX) { left += 1; continue; }
              refs.push(el);
              lines.push(`[${before + refs.length}] ${describe(el)}${state(el)}`);
            }
          };
          walk(document);
          if (left) lines.push(`${left} more elements aren't listed.`);
          return this.frame(lines.join('\n'), refs.length);
        },

        click(ref) {
          const el = element(ref), name = describe(el), target = shown(el) ?? el;
          target.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
          const box = target.getBoundingClientRect();
          const at = { clientX: box.x + box.width / 2, clientY: box.y + box.height / 2, bubbles: true, cancelable: true,
                       composed: true, view: window, detail: 1 };
          el.dispatchEvent(new PointerEvent('pointerover', at));
          el.dispatchEvent(new MouseEvent('mouseover', at));
          el.dispatchEvent(new PointerEvent('pointerdown', { ...at, buttons: 1 }));
          if (el.dispatchEvent(new MouseEvent('mousedown', { ...at, buttons: 1 }))) el.focus({ preventScroll: true });
          el.dispatchEvent(new PointerEvent('pointerup', at));
          el.dispatchEvent(new MouseEvent('mouseup', at));
          // SVG elements have no click().
          if (el.click) el.click(); else el.dispatchEvent(new MouseEvent('click', at));
          return `Clicked ${name}.`;
        },

        type(ref, text) {
          const el = element(ref), name = describe(el);
          const changed = () => {
            el.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertReplacementText' }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
          };
          el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
          el.focus({ preventScroll: true });
          if (el.localName === 'select') {
            const wanted = squash(text), options = [...el.options];
            const option = options.find(o => squash(o.label) === wanted) ?? options.find(o => o.value === wanted);
            if (!option) throw new Error(`${name} has no option ${JSON.stringify(wanted)}.`);
            el.value = option.value;
            option.selected = true;
            changed();
            return `Picked ${JSON.stringify(squash(option.label))} in ${name}.`;
          }
          const isInput = el.localName === 'input', isField = isInput || el.localName === 'textarea';
          if (isInput && ['checkbox', 'radio', 'button', 'submit', 'reset', 'image', 'file'].includes(el.type) || !isField && !el.isContentEditable)
            throw new Error(`${name} doesn't take text.` + (el.type === 'file' ? '' : ' Use browser_click.'));
          if (el.readOnly) throw new Error(`${name} is read-only.`);
          // A multi-line field keeps the newline; only there does Return not submit.
          const submits = text.endsWith('\n') && el.localName !== 'textarea';
          if (submits) text = text.slice(0, -1);
          if (isField) {
            // The prototype's setter: frameworks put their own on the element and ignore what goes through it.
            const prototype = isInput ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype;
            Object.getOwnPropertyDescriptor(prototype, 'value').set.call(el, text);
            changed();
            if (text && !el.value) throw new Error(`${name} didn't accept that text.`);
          } else {
            getSelection().selectAllChildren(el);
            document.execCommand(text ? 'insertText' : 'delete', false, text);
          }
          if (submits && press(el, 'Enter') && isInput && el.form) {
            // As the Return key does: through the form's first submit button, if it has one.
            const button = [...el.form.elements].find(e => e.type === 'submit' || e.type === 'image')
              ?? el.form.querySelector('input[type=image]');
            if (button) button.click(); else el.form.requestSubmit();
          }
          return `Typed into ${name}${submits ? ' and pressed Return' : ''}.`;
        },
      };
    }

    """#

    /// For a tool's result to be text whatever the script returned.
    static func evaluation(of js: String, isExpression: Bool) -> String {
        """
        const result = await (async () => { \(isExpression ? "return (\(js)\n)" : js)
        })();
        if (typeof result === 'string') return result;
        if (result instanceof Error) return String(result);
        if (result instanceof Node) return result.outerHTML ?? result.textContent ?? '';
        try { return JSON.stringify(result, null, 1) ?? String(result); } catch { return String(result); }
        """
    }
}
