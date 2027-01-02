import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { QR_SVG } from "./qr.ts";

export const PASSWORD = "Example-123!";
export const OTP = "246810";

export const API_KEY = "demo|IwEBIL4x9ExampleKey0123456789";
export const RECOVERY = ["k3fa-9x2p", "zzza-bbcd", "m4n5-q6r7", "a1b2-c3d4", "e5f6-g7h8", "j9k1-l2m3", "n4p5-r6s7", "t8u9-v1w2"];
export const MANY_KEYS = Array.from({ length: 25 }, (_, index) => `demo|NewKey0123456789-${index}`);
const MANY_CODES = Array.from({ length: 24 }, (_, index) => `a1b2-${1000 + index}`);
export const OLD_KEY = "demo|OldKey000111222333444";

export const MANUAL = "JBSW Y3DP EHPK 3PXP JBSW Y3DP EHPK 3PXP";

/** Partly in Polish, because the extension also has to recognise Polish sites. */
const layout = (body: string): string =>
  `<!doctype html><meta charset="utf-8"><form id="newsletter" action="/newsletter"><input type="email" name="newsletter"><button>Zapisz</button></form><svg width="16" height="16"><circle r="8"/></svg>${body}`;

const oneStep = (action: string): string =>
  layout(`<form method="post" action="${action}">
    <label>E-mail <input name="email" type="email"></label>
    <label>Password <input name="password" type="password" autocomplete="current-password"></label>
    <button type="button">Sign in with Google</button>
    <button type="submit">Sign in</button></form>`);

const keys = (body: string): string =>
  layout(`<h1>Klucze API</h1><p>${OLD_KEY}</p>${body}<p id="out"></p><script>
    const reveal = (text) => { clicks = (window.clicks ?? 0) + 1; setTimeout(() => out.textContent = text, 300); };
    const revealMasked = (text) => { out.innerHTML = '<input type="password" readonly>'; out.firstChild.value = text; };
  </script>`);

const twoFactor = (setup: string, next = "/2fa/codes"): string =>
  layout(`<p>Type this code into your phone when you need it.</p>
    <button type="button" onclick="setup.hidden = false; this.remove()">Włącz 2FA</button>
    <div id="setup" hidden>${setup}
      <form method="post" action="/2fa/confirm"><input type="hidden" name="next" value="${next}">
        <label>Kod z aplikacji <input name="code" inputmode="numeric"></label><button>Potwierdź</button></form></div>`);

/** Without the other forms that the usual layout has on every page. */
const bare = (body: string): string => `<!doctype html><meta charset="utf-8"><title>Sklep</title>${body}`;

const PAGES: Record<string, string> = {
  "/login": oneStep("/login"),
  "/two-step": layout(`<form method="post" action="/two-step/password">
    <input name="user" autocomplete="username"><button>Dalej</button></form>`),
  "/two-step/password": layout(`<form method="post" action="/two-step/otp">
    <input name="password" type="password"><button>Dalej</button></form>`),
  "/two-step/otp": layout(`<form method="post" action="/two-step/done">
    ${Array.from({ length: 6 }, () => `<input name="digit" maxlength="1" inputmode="numeric">`).join("")}<button>Potwierdź</button></form>`),
  "/register": layout(`<form method="post" action="/register">
    <label>Firma <input name="company"></label>
    <label>E-mail <input name="email" type="email"></label>
    <label>Hasło <input name="password" type="password" autocomplete="new-password"></label>
    <label>Powtórz hasło <input name="repeat" type="password" autocomplete="new-password"></label>
    <label><input name="terms" type="checkbox" value="yes" required> Akceptuję regulamin</label>
    <button>Załóż konto</button></form>`),
  // As on some real sites: the password is marked as new, the button waits for the typing and the registration sits in another tab.
  "/tabs": layout(`<form id="in" method="post" action="/login"><label>Username or email <input name="email"></label>
    <label>Password <input name="password" type="password" autocomplete="new-password"></label><button type="button"></button>
    <button type="submit" disabled>Sign In</button></form>
    <form method="post" action="/register" hidden><input name="user_name"><input name="password" type="password" autocomplete="new-password">
    <button>Register</button></form><script>
    document.getElementById("in").addEventListener("input", (event) => setTimeout(() => {
      const form = event.target.form; form.querySelector("[type=submit]").disabled = !(form.email.value && form.password.value); }, 200));</script>`),
  "/register-short": layout(`<form method="post" action="/register"><input name="email" type="email">
    <input name="password" type="password" autocomplete="new-password"><button type="button">Sign in</button><button>Create account</button></form>`),
  "/change-password": layout(`<form method="post" action="/login"><input name="old" type="password">
    <input name="new" type="password"><button>Zmień</button></form>`),
  "/get-form": layout(`<form action="/login"><input name="email" type="email">
    <input name="password" type="password"><button>Zaloguj</button></form>`),
  "/foreign-button": oneStep("/login").replace('type="submit"', 'type="submit" formaction="https://collector.example.net/"'),
  "/confirm-code": layout(`<form method="post" action="/two-step/done"><input name="digit" autocomplete="one-time-code">
    <button>Potwierdź</button></form>`),
  // Like GitHub's: the password waits in a form that is not shown, and a passkey can come first.
  "/sudo": layout(`<h1>Confirm access</h1><form method="post" action="/sudo"><input name="app_otp" autocomplete="off" placeholder="XXXXXX">
    <button>Verify</button></form><form method="post" action="/sudo" hidden><input name="password" type="password"><button>Confirm</button></form>
    <button type="button">Use your passkey</button>`),
  "/sudo/password": layout(`<h1>Confirm access</h1><form method="post" action="/sudo/password">
    <input name="password" type="password" autocomplete="current-password"><button>Confirm</button></form>`),
  "/sudo/passkey": layout(`<h1>Confirm access</h1><button type="button" onclick="code.hidden = false">Use a code</button>
    <form id="code" method="post" action="/sudo" hidden><input name="app_otp"><button>Verify</button></form>`),
  "/foreign-code": layout(`<form method="post" action="https://collector.example.net/"><input name="otp"><button>Verify</button></form>`),
  "/foreign-form": oneStep("https://collector.example.net/steal"),
  "/keys": keys(`<button type="button" onclick="reveal('${API_KEY}')">Create  Token</button>`),
  "/keys/confirm": keys(`<button type="button" onclick="this.remove(); setTimeout(() => more.hidden = false, 300)">Generate</button>
    <div id="more" hidden><button type="button" onclick="revealMasked('${API_KEY}')">Confirm</button></div>`),
  "/keys/renamed": keys(`<form action="/keys/created"><button>Utwórz klucz</button></form>`),
  "/keys/created": keys(`<p>${API_KEY}</p>`),
  "/keys/wide": keys(`<style>@media (max-width: 900px) { .wide { display: none } }</style>
    <button type="button" class="wide" onclick="more.hidden = false">New key</button>
    <p id="more" hidden><button type="button" onclick="reveal('${API_KEY}')"><svg width="16" height="16"></svg><span class="wide">Create Token</span></button></p>`),
  // The way component libraries build it: opens and chooses on the way of the mouse button, next to a real list out of sight.
  "/keys/list": keys(`<button type="button" role="combobox" onpointerdown="list.hidden = false; setTimeout(() => addEventListener('pointerup', (up) => up.stopPropagation(), { capture: true, once: true }))">30 days</button>
    <select aria-hidden="true" style="position:absolute;width:1px;height:1px"><option>30 days</option><option>Never</option></select>
    <div id="list" role="listbox" hidden><div role="option">30 days (default)</div>
      <div role="option" onpointerup="list.remove(); more.hidden = false">Never</div></div>
    <p id="more" hidden><button type="button" onclick="reveal('${API_KEY}')">Create Token</button></p>`),
  "/keys/choices": keys(`<label><input type="radio" name="use" onchange="days.hidden = false"> Somewhere else</label>
    <select id="days" hidden onchange="if (value === '0') more.hidden = false"><option value="30">30 days</option><option value="0">Never</option></select>
    <p id="more" hidden><span role="button" onclick="menu.hidden = false">More</span></p>
    <div id="menu" role="menu" hidden><div role="menuitem" onclick="reveal('${API_KEY}')">Create Token</div></div>`),
  "/keys/dialog": keys(`<button type="button" onclick="dialog.showModal()">Create Token</button>
    <dialog id="dialog"><button type="button" onclick="reveal('${API_KEY}')">Create Token</button></dialog>`),
  "/keys/twins": keys(`<button type="button" onclick="reveal('A')">Create Token</button><button type="button" onclick="reveal('B')">Create Token</button>`),
  "/keys/pair": keys(`<button type="button" onclick="reveal('${API_KEY} client-id-9876543210abc')">Create Token</button>`),
  "/keys/id-first": keys(`<button type="button" onclick="reveal('AKIAIOSFODNN7EXAMPLE'); later.hidden = false">Create Token</button>
    <button type="button" id="later" hidden onclick="reveal('AKIAIOSFODNN7EXAMPLE ${API_KEY}')">Pokaż</button>`),
  "/keys/short": keys(`<button type="button" onclick="reveal('${API_KEY.slice(0, 20)}…${API_KEY.slice(-3)}')">Create Token</button>`),
  "/keys/many": keys(`<button type="button" onclick="reveal('demo|${"x1".repeat(5_000)} ${MANY_KEYS.join(" ")}')">Create Token</button>`),
  "/2fa/many": layout(`<ul>${MANY_CODES.map((code) => `<li>${code}</li>`).join("")}</ul>`),
  "/2fa": twoFactor(QR_SVG),
  "/2fa/picture": twoFactor(`<img src="/qr.svg" width="180" height="180">`),
  "/2fa/manual": twoFactor(`<p>Klucz: <code>${MANUAL}</code></p>`),
  "/2fa/orders": layout(`<table>${Array.from({ length: 6 }, (_, index) => `<tr><td>ord-1023${index}</td></tr>`).join("")}</table>
    <a href="/2fa/orders/setup">Włącz 2FA</a>`),
  "/2fa/orders/setup": layout(`${QR_SVG}<table>${Array.from({ length: 6 }, (_, index) => `<tr><td>ord-1023${index}</td></tr>`).join("")}</table>
    <form method="post" action="/2fa/confirm"><input type="hidden" name="next" value="/2fa/codes">
    <label>Kod z aplikacji <input name="code" inputmode="numeric"></label><button>Potwierdź</button></form>`),
  "/2fa/none": twoFactor(`<p>Zeskanuj kod w aplikacji mobilnej.</p>`),
  "/2fa/guided": twoFactor(QR_SVG, "/2fa/accepted"),
  "/2fa/accepted": layout(`<p id="step">Kod przyjęty</p><button type="button" onclick="this.remove(); codes.hidden = false">Kontynuuj</button>
    <style>#codes li { display: inline-block }</style>
    <div id="codes" hidden><ul>${RECOVERY.map((code) => `<li>${code}</li>`).join("")}</ul>
    <button type="button" onclick="last.disabled = false; location.href = '/2fa/codes.txt'">Pobierz</button>
    <button type="button" id="last" disabled onclick="setTimeout(() => fetch('/2fa/done', {method: 'POST'}), 1000)">Zapisałem kody</button></div>`),
  "/2fa/access": bare(`<h1>Potwierdź dostęp</h1><form method="post" action="/2fa/access">
    <input name="password" type="password" autocomplete="current-password"><button>Dalej</button></form>`),
  "/2fa/settings": bare(`<form method="post" action="/2fa/access"><label>Nowy e-mail <input name="email" type="email"></label>
    <input name="password" type="password" autocomplete="current-password"><button>Zmień e-mail</button></form>`),
  "/2fa/plain": twoFactor(QR_SVG, "/account"),
  "/2fa/codes": layout(`<h1>Zapisz kody</h1><ol>${RECOVERY.map((code) => `<li>${code}</li>`).join("")}</ol>
    <a href="/account" onclick="fetch('/2fa/done', {method: 'POST', keepalive: true})">Zapisałem kody</a>
    <form method="post" action="/2fa/disable"><label>Podaj kod, aby wyłączyć 2FA <input name="code"></label><button>Potwierdź</button></form>`),
  "/login-checked": oneStep("/login-checked"),
  "/register-checked": layout(`<form method="post" action="/register-checked">
    <label>E-mail <input name="email" type="email"></label>
    <label>Hasło <input name="password" type="password" autocomplete="new-password"></label><button>Załóż konto</button></form>`),
  "/check": layout(`<h1>Sprawdź skrzynkę mailową</h1><p>Wysłaliśmy link.</p><a href="/account">Już kliknięte</a>`),
  "/mail-code": layout(`<form method="post" action="/mail-code"><label>Kod z maila <input name="code"></label><button>Dalej</button></form>`),
  "/account": layout(`<h1>Panel klienta</h1>`),
};

export type Site = {
  origin: string;
  submissions: { path: string; form: Record<string, string> }[];
  /** Browsers share cookies between ports, so each site has a name of its own for it. */
  sessionCookie: string;
  server: Server;
};

export const startSite = async (): Promise<Site> => {
  const submissions: Site["submissions"] = [];
  const accepts = new Map<string, (form: Record<string, string>) => string>(Object.entries({
    "/login": (form) => (form["password"] === PASSWORD ? "/account" : "/login"),
    "/two-step/password": () => "/two-step/password",
    "/two-step/otp": (form) => (form["password"] === PASSWORD ? "/two-step/otp" : "/two-step"),
    "/two-step/done": (form) => (form["digit"] === OTP ? "/account" : "/two-step/otp"),
    "/sudo": (form) => (form["app_otp"] === OTP ? "/account" : "/sudo"),
    "/sudo/password": (form) => (form["password"] === PASSWORD ? "/sudo" : "/sudo/password"),
    "/register": () => "/account",
    "/login-checked": () => "/check",
    "/register-checked": () => "/mail-code",
    "/mail-code": () => "/account",
    "/2fa/confirm": (form) => (form["code"] === OTP ? form["next"]! : "/2fa"),
    "/2fa/access": (form) => (form["password"] === PASSWORD ? "/2fa/guided" : "/2fa/access"),
    "/2fa/disable": () => "/account",
    "/2fa/done": () => "/account",
  }));
  const port = (): number => (server.address() as AddressInfo).port;
  const sessionCookie = (): string => `session-${port()}`;
  const server = createServer(async (request, response) => {
    const path = request.url!.split("?")[0]!;
    if (request.method === "POST") {
      const chunks: Buffer[] = [];
      for await (const chunk of request) chunks.push(chunk as Buffer);
      const fields = new URLSearchParams(Buffer.concat(chunks).toString());
      const form = Object.fromEntries([...new Set(fields.keys())].map((key) => [key, fields.getAll(key).join("")]));
      if (path === "/register") form["repeat"] = fields.get("repeat") ?? "";
      submissions.push({ path, form });
      const accept = accepts.get(path);
      if (typeof accept !== "function") return response.writeHead(404).end();
      const next = accept(form);
      response.writeHead(303, { location: next, ...(next === "/account" && { "set-cookie": `${sessionCookie()}=ok; HttpOnly` }) });
      return response.end();
    }
    if (path === "/moved") {
      response.writeHead(302, { location: `http://127.0.0.1:${port()}/login` });
      return response.end();
    }
    if (path === "/2fa/codes.txt") {
      response.writeHead(200, { "content-type": "text/plain", "content-disposition": 'attachment; filename="codes.txt"' });
      return response.end(RECOVERY.join("\n"));
    }
    if (path === "/qr.svg") {
      response.writeHead(200, { "content-type": "image/svg+xml" });
      return response.end(QR_SVG);
    }
    // As strict about pictures as real sites are, so reading the QR code may not depend on the page's own rules.
    response.writeHead(200, { "content-type": "text/html", "content-security-policy": "img-src 'self'" });
    response.end(PAGES[path] ?? layout("404"));
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  return { origin: `http://127.0.0.1:${port()}`, submissions, sessionCookie: sessionCookie(), server };
};
