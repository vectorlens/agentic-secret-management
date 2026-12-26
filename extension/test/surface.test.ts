import assert from "node:assert/strict";
import { globSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { extensionId } from "./browser.ts";

const extension = join(import.meta.dirname, "..");
const read = (path: string): string => readFileSync(join(extension, path), "utf8");
const manifestText = read("static/manifest.json");
const manifest = JSON.parse(manifestText) as Record<string, unknown>;
const source = globSync(join(extension, "src/*.ts")).map((file) => readFileSync(file, "utf8")).join("\n");

test("neither a page nor another extension can start a task", () => {
  for (const door of ["externally_connectable", "web_accessible_resources", "content_scripts", "commands"]) {
    assert.equal(manifest[door], undefined, door);
  }
  assert.doesNotMatch(source, /onMessageExternal|onConnectExternal|runtime\.onMessage|runtime\.onConnect|postMessage\(.*\*/);
});

test("keeps nothing on disk and writes nothing to the console", () => {
  assert.ok(!(manifest["permissions"] as string[]).includes("storage"));
  assert.doesNotMatch(source, /console\.|localStorage|sessionStorage|indexedDB|chrome\.storage/);
});

test("talks to nothing but the app", () => {
  assert.doesNotMatch(source, /\bfetch\(|XMLHttpRequest|WebSocket|EventSource|sendBeacon|importScripts/);
});

test("keeps the id that the app allows", () => {
  assert.equal(extensionId(), "kohdoknkhjnheadjchhdjgkkfdemgaac");
});

test("has every text in every language", () => {
  const used = [
    ...[...manifestText.matchAll(/__MSG_(\w+)__/g)].map((match) => match[1]!),
    ...[...source.matchAll(/getMessage\("(\w+)"/g)].map((match) => match[1]!),
  ];
  for (const language of ["en", "pl"]) {
    const texts = Object.keys(JSON.parse(read(`static/_locales/${language}/messages.json`)) as object);
    assert.deepEqual(texts.sort(), [...new Set(used)].sort(), language);
  }
});
