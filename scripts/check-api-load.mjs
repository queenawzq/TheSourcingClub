/**
 * Loads every api/*.js the way Vercel runs it: compiled to CommonJS, with
 * require() of a .mjs refused. Node 22+ allows that require and treats the
 * source as ESM, so neither a local run nor a build-time import can see it,
 * and the function then dies at load on Vercel, before its handler runs
 * (registry-assist on #100's preview; _stripe.js before it, 7d7be3b).
 * The fix is always import() inside the function that needs it.
 */
import { readFileSync, readdirSync } from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";
import { transformWithEsbuild } from "vite";

const require = createRequire(import.meta.url);
const Module = require("node:module");
const api = path.resolve(process.argv[2] ?? "api");

// Vite's esbuild is asynchronous and require() is not, so compile first.
const compiled = new Map();
for (const name of readdirSync(api).filter((file) => file.endsWith(".js"))) {
  const filename = path.join(api, name);
  const { code } = await transformWithEsbuild(readFileSync(filename, "utf8"), filename, {
    format: "cjs", loader: "js", platform: "node", target: "node22", sourcemap: false,
  });
  compiled.set(filename, code);
}

const plainJs = Module._extensions[".js"];
Module._extensions[".js"] = (module, filename) => {
  if (!compiled.has(filename)) return plainJs(module, filename);
  module._compile(compiled.get(filename), filename);
};
// A package whose package.json says "type": "module" is ESM even in a .js
// file, and Vercel refuses to require() it just the same (capjs-core on the
// Cap PR's preview). Local Node 22+ quietly allows it.
const isModulePackage = (filename) => {
  for (let dir = path.dirname(filename); dir !== path.dirname(dir); dir = path.dirname(dir)) {
    try {
      return JSON.parse(readFileSync(path.join(dir, "package.json"), "utf8")).type === "module";
    } catch {}
  }
  return false;
};
Module._extensions[".js"] = (module, filename) => {
  if (compiled.has(filename)) return module._compile(compiled.get(filename), filename);
  if (filename.endsWith(".js") && filename.includes(`${path.sep}node_modules${path.sep}`) && isModulePackage(filename)) {
    throw Object.assign(new Error(`static import of ${path.relative(process.cwd(), filename)}: an ES module package, use import()`), { code: "ERR_REQUIRE_ESM" });
  }
  return plainJs(module, filename);
};
Module._extensions[".mjs"] = (_module, filename) => {
  throw Object.assign(new Error(`static import of ${path.relative(process.cwd(), filename)}: use import()`), { code: "ERR_REQUIRE_ESM" });
};

const failures = [];
const routes = [...compiled.keys()].filter((file) => !path.basename(file).startsWith("_"));
for (const file of routes) {
  try {
    if (typeof require(file).default !== "function") failures.push(`${path.basename(file)}: no default handler`);
  } catch (error) {
    failures.push(`${path.basename(file)}: ${error.code ?? error.name} ${error.message.split("\n")[0]}`);
  }
}
// Vercel's compiler leaves import.meta as written, a syntax error in CommonJS
// that stops the route at load (_cap.js on the Cap PR's first preview).
// esbuild above quietly turns it into an empty object, so look at the source.
for (const name of readdirSync(api).filter((file) => file.endsWith(".js"))) {
  const code = readFileSync(path.join(api, name), "utf8").replace(/\/\/.*$/gm, "").replace(/\/\*[\s\S]*?\*\//g, "");
  if (/\bimport\.meta\b/.test(code)) failures.push(`${name}: uses import.meta, a syntax error once Vercel compiles it to CommonJS`);
}
if (failures.length) {
  console.error(`api functions that would not start on Vercel:\n  ${failures.join("\n  ")}`);
  process.exit(1);
}
console.log(`check:api-load: all ${routes.length} api functions load as Vercel runs them`);
