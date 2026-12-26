import { execFileSync } from "node:child_process";
import { cpSync, rmSync } from "node:fs";
import { join } from "node:path";

const extension = join(import.meta.dirname, "..");
const output = join(extension, "../build/extension");

rmSync(output, { recursive: true, force: true });
cpSync(join(extension, "static"), output, { recursive: true });
execFileSync(join(extension, "node_modules/.bin/tsc"), ["-p", join(extension, "src")], { stdio: "inherit" });
console.log(output);
