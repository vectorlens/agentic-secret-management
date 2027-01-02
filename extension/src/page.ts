// A classic script, not a module: chrome.scripting injects it as is, so it may not import or export.
type SignupProfile = import("./protocol.ts").SignupProfile;

// Runs in the extension's isolated world: page scripts cannot see or replace any of this.
globalThis.agenticSecrets ??= (() => {
  const OTP = /otp|totp|2fa|mfa|two.?factor|one.?time|verif\w*.?code|auth\w*.?code|kod\b/i;
  const USERNAME = /user|login|e-?mail|account|identif/i;
  const NEWSLETTER = /newsletter|subscri|search|szukaj/i;
  const OTHER_SIGN_IN = /google|apple|facebook|microsoft|github|linkedin|\bsso\b|passkey|klucz/i;
  const SIGN_IN_TEXT = /^(sign|log).?in$|^zaloguj( się)?$/i;
  const SUBMIT_TEXT = /zaloguj|sign.?in|log.?in|dalej|next|continue|kontynuuj|verify|zweryfikuj|potwierd|submit/i;
  const CAPTCHA = /captcha|arkoselabs|challenges\.cloudflare|turnstile/i;
  const CHECK_ADDRESS = /verif|challenge|captcha|checkpoint|two-?factor|\b(2fa|mfa|otp)\b/i;
  const CHECK_HEADING =
    /verif|check your (e-?mail|inbox)|confirm (your|access|it.?s you)|(enter|sent).{0,20}code|weryfik|potwierd|sprawdź.{0,10}(skrzynk|mail|poczt)|(wpisz|podaj).{0,12}kod/i;
  const TEXT_TYPES = new Set(["text", "email", "tel", ""]);

  const filledSecrets = new Set<HTMLInputElement>();

  const isUsable = (element: HTMLInputElement | HTMLElement): boolean =>
    element.checkVisibility({ opacityProperty: true, visibilityProperty: true }) &&
    element.getBoundingClientRect().width > 0 &&
    !(element instanceof HTMLInputElement && (element.disabled || element.readOnly));

  const inputs = (): HTMLInputElement[] => [...document.querySelectorAll("input")].filter(isUsable);

  const describe = (input: HTMLInputElement): string =>
    [
      input.name,
      input.id,
      input.placeholder,
      input.getAttribute("aria-label"),
      ...[...(input.labels ?? [])].map((label) => label.textContent),
    ].join(" ");

  const isText = (input: HTMLInputElement): boolean => TEXT_TYPES.has(input.type);
  const hasAutocomplete = (input: HTMLInputElement, token: string): boolean =>
    input.autocomplete.split(/\s+/).includes(token);

  const passwordFields = (): HTMLInputElement[] => inputs().filter((input) => input.type === "password");

  /** One current password per form; two of them, or a new one, mean a sign-up or a password change. */
  const currentPasswordFields = (): HTMLInputElement[] => {
    const all = passwordFields();
    return all.filter(
      (input) =>
        (!hasAutocomplete(input, "new-password") || isInSignInForm(input)) &&
        all.filter((other) => other.form === input.form).length === 1,
    );
  };

  /** Some sites mark the password as new even where they ask for the saved one. What the form's only button says decides. */
  const isInSignInForm = ({ form }: HTMLInputElement): boolean => {
    const sends = [...(form?.querySelectorAll<HTMLElement>("button, input[type=submit]") ?? [])].filter(
      (button) => isUsable(button) && button.matches("[type=submit], button:not([type])"),
    );
    return sends.length === 1 && SIGN_IN_TEXT.test(buttonText(sends[0]!).trim());
  };

  /** Read from the attribute: a field named "action" would shadow the form's own property. */
  const submitsTo = (input: HTMLInputElement | undefined): string =>
    URL.parse(
      (input && submitButton(input)?.getAttribute("formaction")) ?? input?.form?.getAttribute("action") ?? "",
      document.baseURI,
    )?.origin ?? "null";

  const otpFields = (): HTMLInputElement[] => {
    const candidates = inputs().filter((input) => isText(input) || input.type === "number" || input.type === "password");
    const marked = candidates.filter((input) => hasAutocomplete(input, "one-time-code"));
    const boxes = candidates.filter((input) => input.maxLength === 1);
    if (boxes.length >= 6) return boxes.slice(0, 6);
    if (marked.length > 0) return marked.slice(0, 1);
    return candidates.filter((input) => input.type !== "password" && OTP.test(describe(input))).slice(0, 1);
  };

  const isOffTopic = (input: HTMLInputElement): boolean =>
    NEWSLETTER.test(`${describe(input)} ${input.form?.id} ${input.form?.className} ${input.form?.getAttribute("action")}`);

  const usernameField = (): HTMLInputElement | undefined => {
    const otp = new Set(otpFields());
    const candidates = inputs().filter((input) => isText(input) && !otp.has(input) && !isOffTopic(input));
    const [password] = currentPasswordFields();
    const beside = password
      ? candidates.filter(
          (input) =>
            input.form === password.form &&
            input.compareDocumentPosition(password) & Node.DOCUMENT_POSITION_FOLLOWING,
        )
      : candidates;
    return (
      beside.find((input) => hasAutocomplete(input, "username")) ??
      beside.findLast((input) => input.type === "email" || USERNAME.test(describe(input))) ??
      (password ? beside.at(-1) : undefined)
    );
  };

  const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!;

  const type = (input: HTMLInputElement, value: string): void => {
    input.focus();
    setValue.call(input, value);
    input.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText" }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
  };

  let blockedSubmit = false;

  /**
   * A page whose scripts have not taken over the form yet would submit it as a GET and put the password in the
   * address, the history and server logs. Runs last, after the page's own handlers.
   */
  const blockSecretInAddress = (event: SubmitEvent): void => {
    const form = event.target as HTMLFormElement;
    const method = event.submitter?.getAttribute("formmethod") ?? form.getAttribute("method") ?? "get";
    const holdsSecret = [...filledSecrets].some((input) => input.form === form && input.value !== "");
    if (event.defaultPrevented || method.toLowerCase() === "post" || !holdsSecret) return;
    event.preventDefault();
    blockedSubmit = true;
  };

  const typeSecret = (input: HTMLInputElement, value: string): void => {
    window.addEventListener("submit", blockSecretInAddress);
    filledSecrets.add(input);
    type(input, value);
  };

  const buttonText = (button: HTMLElement): string =>
    `${button.textContent} ${button.getAttribute("aria-label") ?? ""} ${button instanceof HTMLInputElement ? button.value : ""}`;

  const submitButton = (from: HTMLInputElement): HTMLElement | undefined => {
    const scope: ParentNode = from.form ?? document;
    const buttons = [
      ...scope.querySelectorAll<HTMLElement>("button, input[type=submit], input[type=image], [role=button]"),
    ].filter((button) => isUsable(button) && !OTHER_SIGN_IN.test(buttonText(button)));
    return (
      buttons.find((candidate) => SUBMIT_TEXT.test(buttonText(candidate))) ??
      (from.form ? buttons.find((candidate) => candidate.matches("[type=submit], button:not([type])")) : undefined)
    );
  };

  const submit = async (from: HTMLInputElement): Promise<boolean> => {
    blockedSubmit = false;
    const button = submitButton(from);
    // Many forms turn their button on only after they have noticed what was typed.
    for (let waited = 0; button?.matches(":disabled, [aria-disabled=true]"); waited += 100) {
      if (waited >= 2_000) return false;
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    if (button) button.click();
    else if (from.form) from.form.requestSubmit();
    else return false;
    return !blockedSubmit;
  };

  const newPasswordFields = (): HTMLInputElement[] =>
    passwordFields().filter((input) => !hasAutocomplete(input, "current-password") && !isInSignInForm(input));

  const SIGNUP_FIELDS: { token: string; pattern: RegExp; value: (profile: SignupProfile) => string | undefined }[] = [
    { token: "email", pattern: /e-?mail/i, value: (p) => p.email ?? (p.username.includes("@") ? p.username : undefined) },
    { token: "given-name", pattern: /first.?name|given|imi[eę]/i, value: (p) => p.firstName },
    { token: "family-name", pattern: /last.?name|family|surname|nazwisko/i, value: (p) => p.lastName },
    { token: "organization", pattern: /company|organi[sz]ation|firm[ay]/i, value: (p) => p.company },
    { token: "tel", pattern: /phone|mobile|telefon|\btel\b/i, value: (p) => p.phone },
    { token: "username", pattern: /user.?name|login|nazwa u/i, value: (p) => p.username },
  ];

  const signupFieldFor = (input: HTMLInputElement) =>
    SIGNUP_FIELDS.find((field) => hasAutocomplete(input, field.token)) ??
    (input.type === "email" ? SIGNUP_FIELDS[0] : undefined) ??
    SIGNUP_FIELDS.find((field) => field.pattern.test(describe(input)));

  const signupInputs = (): HTMLInputElement[] =>
    inputs().filter((input) => isText(input) && !isOffTopic(input) && signupFieldFor(input) !== undefined);

  /** Including shadow roots, where component libraries keep their real buttons. */
  const roots = (from: Document | ShadowRoot = document): (Document | ShadowRoot)[] => [
    from,
    ...[...from.querySelectorAll("*")]
      // Chrome throws for anything else, and nearly every page has an SVG icon.
      .filter((element) => element instanceof HTMLElement)
      .map((element) => chrome.dom.openOrClosedShadowRoot(element))
      .filter((root) => root !== null)
      .flatMap((root) => roots(root)),
  ];

  const normal = (text: string): string => text.replace(/\s+/g, " ").trim().toLowerCase();

  const BUTTONS = "button, a, [role=button], input[type=submit], input[type=button]";
  /** Entries of lists and menus, what opens them, and labels of things to tick. */
  const CHOICES = "option, label, [role=option], [role^=menuitem], [role=combobox], [role=tab], [role=radio], [role=checkbox]";

  const canBePressed = (element: HTMLElement): boolean => {
    if (element instanceof HTMLOptionElement) {
      const list = element.closest("select");
      // Lists drawn by the page itself often keep a real one next to them, out of sight.
      return list !== null && isUsable(list) && list.offsetWidth > 1 && !list.closest("[aria-hidden=true]") && !list.disabled;
    }
    if (element instanceof HTMLLabelElement) {
      const { control } = element;
      const ticks = control instanceof HTMLInputElement && /^(radio|checkbox)$/.test(control.type);
      if (!ticks && !(control instanceof HTMLButtonElement)) return false;
    }
    return isUsable(element);
  };

  /** With a dialog open, what lies behind it does not count. */
  const inFront = (elements: HTMLElement[]): HTMLElement[] => {
    if (elements.length < 2) return elements;
    const inDialog = elements.filter((element) => element.closest("dialog:modal, [aria-modal=true]"));
    const reachable = elements.filter((element) => !element.closest("[inert], [aria-hidden=true]"));
    return [inDialog, reachable].find(({ length }) => length > 0) ?? elements;
  };

  const buttonsLabelled = (label: string): HTMLElement[] => {
    const wanted = normal(label);
    const matching = roots()
      .flatMap((root) => [...root.querySelectorAll<HTMLElement>(`${BUTTONS}, ${CHOICES}`)])
      .filter(
        (element) =>
          canBePressed(element) &&
          !element.matches(":disabled, [aria-disabled=true]") &&
          [
            element.innerText,
            element.getAttribute("aria-label") ?? "",
            element instanceof HTMLInputElement ? element.value : "",
          ].some((text) => normal(text) === wanted),
      );
    return inFront(matching.filter((element) => !matching.some((other) => other !== element && element.contains(other))));
  };

  const press = async (element: HTMLElement): Promise<void> => {
    if (element instanceof HTMLOptionElement) {
      element.selected = true;
      for (const type of ["input", "change"]) element.closest("select")?.dispatchEvent(new Event(type, { bubbles: true }));
      return;
    }
    // All that a mouse does, since many lists and menus react before the click. They set themselves up
    // between down and up, so a list that is pressed in no time takes the next press for the end of this one.
    const { left, top, width, height } = element.getBoundingClientRect();
    const at = { bubbles: true, cancelable: true, composed: true, clientX: left + width / 2, clientY: top + height / 2, detail: 1 };
    const pointer = { ...at, pointerId: 1, pointerType: "mouse", isPrimary: true };
    element.dispatchEvent(new PointerEvent("pointermove", pointer));
    element.dispatchEvent(new MouseEvent("mousemove", at));
    element.dispatchEvent(new PointerEvent("pointerdown", { ...pointer, buttons: 1 }));
    element.dispatchEvent(new MouseEvent("mousedown", { ...at, buttons: 1 }));
    await new Promise((resolve) => setTimeout(resolve, 80));
    element.dispatchEvent(new PointerEvent("pointerup", pointer));
    element.dispatchEvent(new MouseEvent("mouseup", at));
    if (element.isConnected) element.click();
  };

  const canClick = (label: string): "clicked" | "missing" | "ambiguous" =>
    (["missing", "clicked"] as const)[buttonsLabelled(label).length] ?? "ambiguous";

  const CUT_SHORT = /…|\.{3}|\*{3}|•/;

  const keysIn = (text: string, prefix: string | null): string[] => {
    if (prefix === null) {
      return text
        .split(/\s+/)
        .filter((word) => /^[\x21-\x7e]{16,}$/.test(word) && /\d/.test(word) && /[a-z]/i.test(word))
        .filter((word) => !CUT_SHORT.test(word) && !/:\/\/|^[^@]+@[^@]+\.[a-z]+$/i.test(word));
    }
    // The whole word around the prefix, so that a value the page cut short is recognised as such.
    return text
      .split(/[\s"'`<>,;]+/)
      .map((word) => word.slice(Math.max(0, word.indexOf(prefix))))
      .filter((word) => word.startsWith(prefix) && word.length >= 16 && !CUT_SHORT.test(word));
  };

  const visibleTexts = (): string[] =>
    roots().flatMap((root) =>
      root instanceof Document
        ? [root.body?.innerText ?? ""]
        : [...root.children].map((child) => (child instanceof HTMLElement ? child.innerText : "")),
    );

  type Picture = HTMLImageElement | HTMLCanvasElement | SVGSVGElement;

  const imageOf = async (svg: SVGSVGElement): Promise<HTMLImageElement> => {
    const image = new Image();
    image.src = `data:image/svg+xml,${encodeURIComponent(new XMLSerializer().serializeToString(svg))}`;
    await image.decode();
    return image;
  };

  /** Enlarged, on white and with a margin: many sites draw the code on a transparent background. */
  const onWhite = async (picture: Picture): Promise<OffscreenCanvas> => {
    const { width, height } = picture.getBoundingClientRect();
    const canvas = new OffscreenCanvas(width * 2 + 80, height * 2 + 80);
    const context = canvas.getContext("2d")!;
    context.fillStyle = "white";
    context.fillRect(0, 0, canvas.width, canvas.height);
    context.drawImage(picture instanceof SVGSVGElement ? await imageOf(picture) : picture, 40, 40, width * 2, height * 2);
    return canvas;
  };

  const qrCodes = async (): Promise<string[]> => {
    const pictures = roots()
      .flatMap((root) => [...root.querySelectorAll<Picture>("img, canvas, svg")])
      .filter((picture) => {
        const { width, height } = picture.getBoundingClientRect();
        return width >= 80 && Math.abs(width - height) < width * 0.2 && picture.checkVisibility();
      });
    const detector = new BarcodeDetector({ formats: ["qr_code"] });
    const read = async (picture: Picture): Promise<string[]> =>
      (await detector.detect(await onWhite(picture))).map((code) => code.rawValue);
    // A picture from another site cannot be read; the written-out secret or the person is the way then.
    return (await Promise.all(pictures.map((picture) => read(picture).catch(() => [])))).flat();
  };

  const twoFactorSetup = async (): Promise<{ links: string[]; manual: string[] }> => {
    const all = roots();
    const values = all
      .flatMap((root) => [...root.querySelectorAll<HTMLInputElement | HTMLTextAreaElement>("input, textarea")])
      .filter((field) => field.checkVisibility() && field.type !== "password")
      .map((field) => field.value);
    const texts = [...visibleTexts(), ...values];
    const links = [
      ...all.flatMap((root) => [...root.querySelectorAll<HTMLAnchorElement>("a[href^='otpauth:']")].map((link) => link.href)),
      ...texts.flatMap((text) => text.match(/otpauth:\/\/\S+/g) ?? []),
      ...(await qrCodes()),
    ].filter((link) => link.startsWith("otpauth://totp/"));
    const manual = texts
      .flatMap((text) => text.match(/(?<![\w-])(?:[a-z2-7]{4}[ -]?){4,32}(?![\w-])/gi) ?? [])
      .map((secret) => secret.trim())
      // Four-letter words in a row look the same, but they have no digits and are not all capitals.
      .filter((secret) => /[2-7]/.test(secret) || secret === secret.toUpperCase());
    return { links: [...new Set(links)], manual: [...new Set(manual)] };
  };

  /** Piece by piece, because innerText runs codes placed side by side (as on GitHub) into one long word. */
  const textPieces = (): string =>
    roots()
      .flatMap((root) => {
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        const pieces: string[] = [];
        while (walker.nextNode()) {
          const { parentElement, textContent } = walker.currentNode;
          if (parentElement?.checkVisibility({ visibilityProperty: true })) pieces.push(textContent ?? "");
        }
        return pieces;
      })
      .join("\n");

  const MIN_RECOVERY_CODES = 5;
  /** List numbers and "copy" buttons may stand between two codes. */
  const MAX_GAP = 3;

  /**
   * A list of short codes of one shape, such as ten times "abcd-1234". Any code may happen to have no digit, so the
   * list is judged as a whole: a stray word saved with it does no harm, a missing code does.
   */
  const recoveryCodes = (): string[] => {
    const NARROW = "\u2009";
    const lists: string[][] = [];
    const fields = roots()
      .flatMap((root) => [...root.querySelectorAll<HTMLInputElement | HTMLTextAreaElement>("input, textarea")])
      .filter((field) => field.checkVisibility() && field.type !== "password");
    for (const text of [...visibleTexts(), textPieces(), fields.map((field) => field.value).join("\n")]) {
      const open = new Map<string, { codes: string[]; last: number }>();
      const words = text.replace(/\b(\d{3,5}) (\d{3,5})\b/g, `$1${NARROW}$2`).split(/[^\S\u2009]+/);
      words.forEach((word, position) => {
        if (!/^[a-z0-9]{3,16}(?:[-\u2009][a-z0-9]{3,12}){0,5}$/i.test(word) || word.length < 6) return;
        const shape = word.replace(/[a-z0-9]/gi, "x");
        const list = open.get(shape);
        if (list && position - list.last <= MAX_GAP) {
          list.codes.push(word.replaceAll(NARROW, " "));
          list.last = position;
          return;
        }
        const codes = [word.replaceAll(NARROW, " ")];
        open.set(shape, { codes, last: position });
        lists.push(codes);
      });
    }
    const [longest] = lists
      .map((codes) => [...new Set(codes)])
      .filter((codes) => codes.length >= MIN_RECOVERY_CODES)
      .filter((codes) => codes.filter((code) => /\d/.test(code)).length * 2 >= codes.length)
      .sort((a, b) => b.length - a.length);
    return longest ?? [];
  };

  const keyTexts = (prefix: string | null): { shown: string[]; hidden: string[] } => {
    const fields = roots()
      .flatMap((root) => [...root.querySelectorAll<HTMLInputElement | HTMLTextAreaElement>("input, textarea")])
      .filter((field) => field.checkVisibility({ visibilityProperty: true }) && !/password/.test(field.autocomplete));
    const isMasked = (field: HTMLElement): boolean => field instanceof HTMLInputElement && field.type === "password";
    const unique = (values: string[]): string[] => [...new Set(values.flatMap((value) => keysIn(value, prefix)))];
    return {
      shown: unique([...visibleTexts(), ...fields.filter((field) => !isMasked(field)).map((field) => field.value)]),
      hidden: unique(fields.filter(isMasked).map((field) => field.value)),
    };
  };

  let personClicked = false;
  window.addEventListener(
    "click",
    (event) => {
      const onButton = event.composedPath().some(
        (node) => node instanceof Element && node.matches(BUTTONS),
      );
      personClicked ||= event.isTrusted && onButton;
    },
    true,
  );

  return {
    canClick,
    click: async (label) => {
      const result = canClick(label);
      if (result === "clicked") await press(buttonsLabelled(label)[0]!);
      return result;
    },
    keyTexts,
    twoFactorSetup,
    recoveryCodes,
    personClicked: () => personClicked,
    onlyAsksPassword: () =>
      currentPasswordFields().length === 1 &&
      inputs().length === 1 &&
      ![...document.querySelectorAll<HTMLElement>("textarea, select")].some(isUsable),

    loginFields: () => ({
      username: usernameField() !== undefined,
      password: currentPasswordFields().length > 0,
      otp: otpFields().length > 0,
      submitsTo: submitsTo(currentPasswordFields()[0] ?? otpFields()[0] ?? usernameField()),
      codeSubmitsTo: submitsTo(otpFields()[0]),
    }),

    fillLogin: async ({ username, password, otp }) => {
      const usernameInput = usernameField();
      const [passwordInput] = currentPasswordFields();
      const otpInputs = otpFields();
      if (username && usernameInput) type(usernameInput, username);
      if (password && passwordInput) typeSecret(passwordInput, password);
      if (otp) otpInputs.forEach((input, index) => typeSecret(input, otpInputs.length > 1 ? (otp[index] ?? "") : otp));
      const last = (otp && otpInputs.at(-1)) || (password && passwordInput) || (username && usernameInput);
      return last ? submit(last) : false;
    },

    waitsForPerson: () => {
      const headings = [...document.querySelectorAll<HTMLElement>("h1, h2, [role=heading]")].filter(isUsable);
      const captchas = [...document.querySelectorAll<HTMLElement>("iframe")].filter((frame) => {
        const { width, height } = frame.getBoundingClientRect();
        return CAPTCHA.test(frame.getAttribute("src") ?? "") && width >= 200 && height >= 60 && isUsable(frame);
      });
      return (
        otpFields().length > 0 ||
        captchas.length > 0 ||
        CHECK_ADDRESS.test(location.pathname) ||
        headings.some((heading) => CHECK_HEADING.test(heading.innerText))
      );
    },
    onlySetsPassword: () => passwordFields().length > 0 && currentPasswordFields().length === 0,
    hasSignupFields: () => newPasswordFields().length > 0 || signupInputs().length > 0,
    signupSubmitsTo: () => submitsTo(newPasswordFields()[0] ?? signupInputs()[0]),
    needsNewPassword: () => newPasswordFields().some((input) => input.value === ""),
    hasNewPasswordField: () => newPasswordFields().length > 0,

    fillSignup: (profile, password) => {
      for (const input of signupInputs().filter((input) => input.value === "")) {
        const value = signupFieldFor(input)?.value(profile);
        // Leaves alone what the person is typing or has cleared on purpose.
        if (value && document.activeElement !== input && !input.dataset["agenticSecrets"]) {
          input.dataset["agenticSecrets"] = "1";
          type(input, value);
        }
      }
      if (password) for (const input of newPasswordFields()) if (input.value === "") typeSecret(input, password);
    },

    clearSecrets: () => {
      for (const input of filledSecrets) type(input, "");
      filledSecrets.clear();
    },
  };
})();
