// Runs in the extension's isolated world of one document. It only knows the fixed operations below: what a page
// says is returned as data, and nothing from Zeus or from the page is ever run as code.
(() => {
  if (globalThis.zeusPage) return;

  const MAX_CONTROLS = 250, MAX_TEXTS = 200, MAX_TEXT = 400, MAX_OPTIONS = 60;
  // crypto.randomUUID is missing on pages without https.
  const token = [...crypto.getRandomValues(new Uint32Array(4))].map((part) => part.toString(16)).join('-');
  const elements = new Map(), numbers = new WeakMap();
  let count = 0;

  const EDITABLE = '[contenteditable=""], [contenteditable="true"], [contenteditable="plaintext-only"], [role="textbox"]';
  const CONTROLS = `input, select, textarea, button, a[href], summary, ${EDITABLE}, [role="button"], [role="link"], `
    + '[role="checkbox"], [role="radio"], [role="switch"], [role="tab"], [role="option"], [role="menuitem"], [role="combobox"], [role="spinbutton"]';

  const clean = (text) => (text ?? '').replace(/\s+/g, ' ').trim().slice(0, MAX_TEXT);

  function isShown(element) {
    if (!element.isConnected || element.closest('[hidden], [inert], [aria-hidden="true"]')) return false;
    if (element.checkVisibility && !element.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) return false;
    const box = element.getBoundingClientRect();
    return box.width > 0 && box.height > 0;
  }

  // Shadow roots that the page keeps open hold ordinary controls too.
  function* all(root, selector) {
    for (const element of root.querySelectorAll('*')) {
      if (element.matches(selector)) yield element;
      if (element.shadowRoot) yield* all(element.shadowRoot, selector);
    }
  }

  const referred = (element, attribute) => (element.getAttribute(attribute) ?? '').split(/\s+/).filter(Boolean)
    .map((id) => element.getRootNode().getElementById?.(id)).filter(Boolean);

  function isInProtected(element) {
    for (let one = element; one; one = one.parentElement) if (one.matches(EDITABLE) && isProtected(one)) return true;
    return false;
  }

  // What stands in an element, without the secrets that somebody writes in it.
  function textOf(element, isWhole = false) {
    if (!element || isInProtected(element)) return '';
    const plain = () => (isWhole ? element.textContent : element.innerText);
    if (![...element.querySelectorAll(EDITABLE)].some(isProtected)) return plain();
    const parts = [], walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const parent = walker.currentNode.parentElement;
      if (!parent.closest('script, style, noscript, template') && !isInProtected(parent) && (isWhole || isShown(parent))) parts.push(walker.currentNode.data);
    }
    return parts.join(' ');
  }

  function label(element) {
    const named = referred(element, 'aria-labelledby').map((one) => textOf(one, true)).join(' ');
    if (clean(named)) return clean(named);
    if (clean(element.getAttribute('aria-label'))) return clean(element.getAttribute('aria-label'));
    const labels = [...(element.labels ?? [])].map((one) => {
      // The value of a list inside its label is not part of the name.
      const copy = one.cloneNode(true);
      copy.querySelectorAll(`input, select, textarea, button, ${EDITABLE}`).forEach((inner) => inner.remove());
      return copy.textContent;
    }).join(' ');
    if (clean(labels)) return clean(labels);
    if (element.matches('input[type="submit"], input[type="button"], input[type="reset"]')) return clean(element.value) || element.type;
    if (!element.matches('input, select, textarea') && clean(textOf(element))) return clean(textOf(element));
    return clean(element.getAttribute('placeholder') || element.getAttribute('title') || element.querySelector?.('img[alt]')?.alt || element.getAttribute('name'));
  }

  function kind(element) {
    const role = element.getAttribute('role');
    if (element.matches('select')) return 'list';
    if (element.matches('input[type="checkbox"], [role="checkbox"], [role="switch"]')) return 'checkbox';
    if (element.matches('input[type="radio"], [role="radio"]')) return 'radio';
    if (element.matches('input[type="submit"], input[type="button"], input[type="reset"], input[type="image"], button, summary, [role="button"]')) return 'button';
    if (element.matches('input[type="date"], input[type="time"], input[type="datetime-local"], input[type="month"], input[type="week"], input[type="file"]')) return element.type;
    if (element.matches(`input, textarea, ${EDITABLE}, [role="spinbutton"]`)) return 'field';
    return role || 'link';
  }

  // Whole words in several languages. \b does not see the end of a word such as "parolă".
  const SECRET = new RegExp('(?<![\\p{L}\\p{N}])(?:' + [
    'pass(?:word|code|phrase|wd)s?', 'pwd', 'passwort', 'kennwort', 'parol[aăei]+', 'mot de passe', 'contrase[nñ]a', 'senha', 'wachtwoord',
    'cv[vc]2?', 'csc', 'otp', 'totp', 'mfa', '2fa', 'iban', 'cc ?(?:num|number|no|nr|csc)',
    '(?:security|verification|authentication|authenticator|sms|one time|single use|login|sign in|access|cod de) ?(?:code|pin|passcode|securitate|verificare)',
    'verification code', 'cod(?:ul)? (?:de )?(?:securitate|verificare)',
    '(?:credit|debit|bank|payment)? ?card ?(?:number|num|no|nr)', '(?:credit|debit) ?card', 'num[aă]r(?:ul)? (?:de )?card(?:ului)?', 'kartennummer', 'num[eé]ro de (?:la )?carte',
    'social security(?: number)?', 'ssn', 'cnp', 'seed phrase', 'recovery phrase', 'private key', 'api key', 'secret key', 'secret(?! santa)',
  ].join('|') + ')(?![\\p{L}\\p{N}])', 'iu');
  // A pin is also a mark on a map or a board, and in some countries a postal code.
  const PIN = /(?<!\b(?:map|drop|move|add|board|postal|area|push|location) )\bpin\b(?! (?:on|to|it|this|title|name|description|note|message|post|comment|item|tab|map|board|search|location|place|address|colou?r)\b)/i;
  // "cardNumber", "card_number" and "card-number" are "card number".
  const words = (text) => String(text ?? '').replace(/(\p{Ll})(\p{Lu})/gu, '$1 $2').replace(/[_\-.:[\]*]+/g, ' ').replace(/\s+/g, ' ');

  // Passwords, codes and cards are neither read nor filled in.
  // Filled in from the vault: from then on nobody reads it, whatever the field is called.
  const vaulted = new WeakSet();

  function isProtected(element) {
    if (vaulted.has(element)) return true;
    const purpose = `${element.getAttribute('autocomplete') ?? ''}`.toLowerCase();
    if (element.matches('input[type="password"]') || /\bcc-|one-time-code|(?:current|new)-password/.test(purpose)) return true;
    if (!element.matches(`input, textarea, ${EDITABLE}`) || ['button', 'checkbox', 'radio'].includes(kind(element))) return false;
    if (purpose === 'postal-code') return false;
    // The label of a text that is being written can be the text itself, which says nothing about its purpose.
    const name = element.matches('input, textarea') ? label(element)
      : [element.getAttribute('aria-label'), ...referred(element, 'aria-labelledby').filter((one) => !one.contains(element) && !element.contains(one)).map((one) => one.textContent)].join(' ');
    const names = [name, element.getAttribute('name'), element.getAttribute('placeholder')].map(words);
    return names.some((text) => SECRET.test(text) || PIN.test(text)) || [element.id, element.getAttribute('data-testid')].map(words).some((text) => SECRET.test(text) || PIN.test(text));
  }

  function vaultHint(element) {
    const purpose = `${element.getAttribute('autocomplete') ?? ''}`.toLowerCase();
    const names = [label(element), element.getAttribute('name'), element.getAttribute('placeholder'), element.id, element.getAttribute('data-testid')].map(words).join(' ').toLowerCase();
    if (/one-time-code/.test(purpose) || /\b(?:otp|totp|mfa|2fa|verification code|security code|one time code|sms code)\b/.test(names)) return 'otp';
    if (/\bcc-csc\b/.test(purpose) || /\b(?:cv[vc]2?|csc)\b/.test(names)) return 'card.cvv';
    if (/\bcc-exp/.test(purpose) || /\bexpir/.test(names)) return 'card.exp';
    if (/\bcc-name\b/.test(purpose) || /\bcard ?holder|name on card\b/.test(names)) return 'card.name';
    if (/\bcc-number\b/.test(purpose) || /\bcard ?(?:number|num|no|nr)|num[aă]r.*card|kartennummer\b/.test(names)) return 'card.number';
    if (element.matches('input[type="password"]') || /\bpass(?:word|code|wd)|parol/.test(names)) return 'password';
    return 'secret';
  }

  // The name and the date on a card are no secrets by themselves, but belong to it.
  const takesVault = (element) => element.matches('input, textarea') && (isProtected(element) || vaultHint(element) !== 'secret');

  // Says that this is still the control that was read, also when the page reuses the same element for another one.
  const signature = (element) => [element.localName, element.type ?? '', element.getAttribute('name') ?? '', kind(element), label(element), element.getAttribute('href') ?? '', owner(element)].join('|');

  // "Ends in 00:12", "01:59:03" and "5 minutes ago" go on by themselves. "Table at 19:00" and "Check-in: 14:00" do not.
  const CLOCK = /\d+:\d\d:\d\d|(?<!(?:check|clock|log|sign)(?:ed|ged)?[ -])\b(in|left|remaining|ends):? \d+:\d\d|\d+:\d\d(?= (?:left|remaining))|\d+ ?(?:s|sec|seconds?|m|min|minutes?|h|hours?)(?= (?:ago|left|remaining))|\bjust now\b/gi;

  // Whose "Delete" it is. A row that says something else now belongs to somebody else. What stands around a field may
  // change while it is filled in, so there only the first cell counts.
  function owner(element) {
    if (!element.closest('tr, li')) return group(element);
    const row = element.closest('tr, li');
    if (['button', 'link'].includes(kind(element))) return clean(textOf(row)).replace(CLOCK, '').slice(0, 200);
    return row.cells ? clean(textOf(row.cells[0])).slice(0, 80) : '';
  }

  function value(element) {
    if (isProtected(element)) return element.value || (element.isContentEditable && clean(element.textContent)) ? '(hidden)' : '';
    if (element.matches('select')) return [...element.selectedOptions].map((option) => clean(option.textContent)).join(', ');
    if (['checkbox', 'radio'].includes(kind(element))) return isChecked(element) ? 'on' : 'off';
    if ('value' in element && !element.matches('button, input[type="submit"], input[type="button"], input[type="reset"], li')) return String(element.value).slice(0, 2000);
    return element.isContentEditable ? textOf(element).slice(0, 2000) : '';
  }

  const isChecked = (element) => 'checked' in element ? element.checked : element.getAttribute('aria-checked') === 'true';
  const isDisabled = (element) => element.disabled === true || element.getAttribute('aria-disabled') === 'true' || element.closest('fieldset[disabled]') !== null;

  function problem(element) {
    const described = referred(element, 'aria-errormessage').map((one) => textOf(one, true)).join(' ');
    if (element.getAttribute('aria-invalid') === 'true') return clean(described) || 'marked as wrong';
    return element.willValidate && !element.checkValidity() && element.value ? clean(element.validationMessage) : '';
  }

  function group(element) {
    const near = element.closest('fieldset, form, [role="group"], [role="dialog"], dialog, section, article, tr, li');
    if (!near) return '';
    if (near.matches('tr, li')) return clean(textOf(near)).slice(0, 80);
    return clean(near.getAttribute('aria-label') || textOf(near.querySelector(':scope > legend, :scope > h1, :scope > h2, :scope > h3, :scope > h4'), true)).slice(0, 80);
  }

  const openDialog = () => [...all(document, 'dialog[open], [role="dialog"], [role="alertdialog"]')].filter(isShown).at(-1) ?? null;

  function number(element) {
    if (!numbers.has(element)) {
      numbers.set(element, ++count);
      elements.set(count, new WeakRef(element));
    }
    return numbers.get(element);
  }

  function describe(element) {
    const dialog = openDialog();
    const entry = { element: number(element), signature: signature(element), kind: kind(element), label: label(element), value: value(element), group: group(element) };
    if (isDisabled(element)) entry.disabled = true;
    if (element.required || element.getAttribute('aria-required') === 'true') entry.required = true;
    if (isProtected(element)) {
      entry.protected = true;
      entry.vaultHint = vaultHint(element);
    } else if (takesVault(element)) entry.vaultHint = vaultHint(element);
    if (dialog && !dialog.contains(element)) entry.covered = true;
    if (problem(element)) entry.problem = problem(element);
    if (element.matches('select')) entry.options = [...element.options].slice(0, MAX_OPTIONS).map((option) => clean(option.textContent));
    return entry;
  }

  function texts() {
    const found = [], walker = document.createTreeWalker(document.body ?? document, NodeFilter.SHOW_TEXT);
    let block = null, line = '';
    const finish = () => { if (clean(line)) found.push(clean(line)); line = ''; };
    while (walker.nextNode() && found.length < MAX_TEXTS) {
      const parent = walker.currentNode.parentElement;
      if (!parent || parent.closest('script, style, noscript, template, select, textarea, button, label, option') || !isShown(parent) || isInProtected(parent)) continue;
      const own = parent.closest('p, li, td, th, h1, h2, h3, h4, h5, h6, dt, dd, div, section, article, output, [role="status"], [role="alert"]') ?? parent;
      if (own !== block) finish();
      block = own;
      line += walker.currentNode.data;
    }
    finish();
    return found;
  }

  function read() {
    const controls = [];
    let isCut = false;
    for (const element of all(document, CONTROLS)) {
      if (element.matches('input[type="hidden"]') || !isShown(element)) continue;
      if (controls.length === MAX_CONTROLS) { isCut = true; break; }
      controls.push(describe(element));
    }
    const dialog = openDialog();
    return {
      ok: true, document: token, title: document.title, url: location.origin + location.pathname, controls, texts: texts(), isCut,
      frames: document.querySelectorAll('iframe, frame').length, dialog: dialog ? clean(textOf(dialog)).slice(0, 300) : null,
      isLoading: document.readyState !== 'complete',
    };
  }

  const fail = (code, message, extra = {}) => ({ ok: false, code, message, ...extra });

  function setText(element, text) {
    element.focus({ preventScroll: true });
    if (element.isContentEditable) {
      getSelection().selectAllChildren(element);
      document.execCommand('insertText', false, text);
      return;
    }
    const owner = element.matches('textarea') ? HTMLTextAreaElement : HTMLInputElement;
    Object.getOwnPropertyDescriptor(owner.prototype, 'value').set.call(element, text);
    element.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: text }));
    element.dispatchEvent(new Event('change', { bubbles: true }));
  }

  const later = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

  // Everything is checked in the same turn as the change, so nothing can move in between.
  function find(request) {
    if (request.document !== token) return fail('document_changed', 'This page was loaded again since it was read.');
    const element = elements.get(request.element)?.deref();
    if (!element?.isConnected) return fail('control_gone', 'The control is no longer on the page.');
    if (signature(element) !== request.signature) return fail('control_changed', `There is another control now: "${label(element)}".`);
    if (!isShown(element)) return fail('control_hidden', 'The control is not shown now.');
    if (isDisabled(element)) return fail('control_disabled', 'The control cannot be used now.');
    const dialog = openDialog();
    if (dialog && !dialog.contains(element)) return fail('control_covered', 'A dialog is open in front of it.');
    return element;
  }

  async function act(request) {
    if (request.op === 'scroll' && request.element == null) {
      if (request.document !== token) return fail('document_changed', 'This page was loaded again since it was read.');
      const root = document.scrollingElement ?? document.documentElement, before = root.scrollTop;
      root.scrollBy({ top: Number(request.value) || 0, behavior: 'instant' });
      return { ok: true, moved: Math.round(root.scrollTop - before) };
    }
    const element = find(request);
    if (!(element instanceof Element)) return element;
    if (request.op === 'scroll') {
      element.scrollIntoView({ block: 'center', behavior: 'instant' });
      return { ok: true };
    }
    if (isProtected(element) && request.op !== 'click' && request.op !== 'fill_vault') return fail('protected', 'Passwords, codes and card numbers are left to the person.');
    switch (request.op) {
      case 'fill': {
        if (element.readOnly) return fail('control_disabled', 'The field cannot be changed.');
        if (!['field', 'date', 'time', 'datetime-local', 'month', 'week', 'combobox'].includes(kind(element)) || element.matches('select')) return fail('wrong_kind', `This is a ${kind(element)}, not a field.`);
        setText(element, request.value ?? '');
        await later(60);
        return settled(element, request.value ?? '');
      }
      case 'fill_vault': {
        if (element.readOnly) return fail('control_disabled', 'The field cannot be changed.');
        if (!['field', 'date', 'time', 'datetime-local', 'month', 'week', 'combobox'].includes(kind(element)) || element.matches('select')) return fail('wrong_kind', `This is a ${kind(element)}, not a field.`);
        if (!takesVault(element)) return fail('wrong_kind', 'This is no field for a password, code or card, so the saved value was not put into it.');
        const wanted = request.value ?? '';
        vaulted.add(element);
        setText(element, wanted);
        await later(60);
        if (!element.isConnected) return fail('control_replaced', 'The page replaced the protected field after fill.', { sent: true });
        return element.value === wanted
          ? { ok: true, value: '(filled from vault)', problem: problem(element) || undefined }
          : fail('not_accepted', 'The protected field did not accept the vault value.', { sent: true });
      }
      case 'select': {
        if (!element.matches('select')) return fail('wrong_kind', 'This is no choice list. Click it and then the choice.');
        const fits = [...element.options].filter((option) => clean(option.textContent) === clean(request.value));
        const loose = fits.length ? fits : [...element.options].filter((option) => clean(option.textContent).toLowerCase() === clean(request.value).toLowerCase());
        if (loose.length !== 1) return fail(loose.length ? 'ambiguous' : 'no_such_choice', `The list holds: ${[...element.options].slice(0, MAX_OPTIONS).map((option) => clean(option.textContent)).join(', ')}`);
        if (loose[0].disabled) return fail('control_disabled', 'This choice cannot be taken.');
        element.focus({ preventScroll: true });
        element.value = loose[0].value;
        loose[0].selected = true;
        element.dispatchEvent(new Event('input', { bubbles: true }));
        element.dispatchEvent(new Event('change', { bubbles: true }));
        await later(60);
        return settled(element, clean(loose[0].textContent));
      }
      case 'check': {
        if (!['checkbox', 'radio'].includes(kind(element))) return fail('wrong_kind', 'This is no checkbox.');
        const wanted = request.value !== 'off';
        if (isChecked(element) !== wanted) element.click();
        await later(60);
        return settled(element, wanted ? 'on' : 'off');
      }
      case 'click':
        element.focus({ preventScroll: true });
        element.click();
        return { ok: true, sent: true };
      default:
        return fail('unknown_operation', 'Unknown operation.');
    }
  }

  function settled(element, wanted) {
    if (!element.isConnected) return fail('control_replaced', 'The page put another control in its place, so nobody knows what it holds. Read it again.', { sent: true });
    const now = value(element);
    return now === wanted ? { ok: true, value: now, problem: problem(element) || undefined }
      : fail('not_accepted', `The control now holds "${now}" and not "${wanted}".`, { value: now, sent: true });
  }

  globalThis.zeusPage = (request) => (request.op === 'read' ? read() : act(request));
})();
