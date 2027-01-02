#!/usr/bin/env node
// build.mjs — bump the version in the .toc and build the publish archive.
//
// Usage (run from anywhere; paths resolve relative to this file):
//   node build.mjs              bump patch (1.4.4 -> 1.4.5) and build
//   node build.mjs patch        same as above
//   node build.mjs minor        bump minor (1.4.4 -> 1.5.0)
//   node build.mjs major        bump major (1.4.4 -> 2.0.0)
//   node build.mjs --to 1.4.4   set an exact version (no bump)
//   node build.mjs --dry-run    show the version change without touching anything
//
// The archive contains everything the game loads (.toc, .lua, the Edit Mode
// textures and the Fx animation textures) inside a ConsumeCheck/ folder, with
// dev docs, this script, repository assets, the git metadata and the previous
// archive excluded.

import { readFileSync, writeFileSync, rmSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const ADDON_NAME = "ConsumeCheck";
const HERE = dirname(fileURLToPath(import.meta.url));
const ADDONS_DIR = resolve(HERE, "..");
const TOC_NAME = `${ADDON_NAME}.toc`;
const TOC_PATH = join(HERE, TOC_NAME);
const ZIP_PATH = join(HERE, `${ADDON_NAME}.zip`);

// Mirrors the AGENTS.md zip rule: first entry is essential (otherwise the old
// zip would be nested inside the new one), then site assets and dev docs.
// The dev-tooling entries (.DS_Store, build.mjs) are not game files either.
const EXCLUDES = [
  `${ADDON_NAME}/${ADDON_NAME}.zip`,
  `${ADDON_NAME}/assets`,
  `${ADDON_NAME}/assets/*`,
  `${ADDON_NAME}/DESCRIPTION.md`,
  `${ADDON_NAME}/CHANGELOG.md`,
  `${ADDON_NAME}/AGENTS.md`,
  `${ADDON_NAME}/README.md`,
  `${ADDON_NAME}/build.mjs`,
  `${ADDON_NAME}/.git`,
  `${ADDON_NAME}/.git/*`,
  `${ADDON_NAME}/.gitignore`,
  `${ADDON_NAME}/.DS_Store`,
  `*.DS_Store`,
];

// What a correct archive contains — verified after every build.
const EXPECTED = [
  `${ADDON_NAME}/`,
  `${ADDON_NAME}/${TOC_NAME}`,
  `${ADDON_NAME}/${ADDON_NAME}.lua`,
  `${ADDON_NAME}/Textures/`,
  `${ADDON_NAME}/Textures/Editmode/`,
  `${ADDON_NAME}/Textures/Editmode/editmodeui.blp`,
  `${ADDON_NAME}/Textures/Editmode/editmodeuihighlightbackground.blp`,
  `${ADDON_NAME}/Textures/Editmode/editmodeuiselectedbackground.blp`,
  `${ADDON_NAME}/Textures/Editmode/editmodeuivertical.blp`,
  `${ADDON_NAME}/Textures/Fx/`,
  `${ADDON_NAME}/Textures/Fx/fx_glint.tga`,
  `${ADDON_NAME}/Textures/Fx/fx_mote.tga`,
  `${ADDON_NAME}/Textures/Fx/fx_ring.tga`,
  `${ADDON_NAME}/Textures/Fx/fx_streak.tga`,
];

function parseArgs(argv) {
  const args = argv.slice(2);
  let level = "patch";
  let to = null;
  let dryRun = false;
  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (arg === "--dry-run") {
      dryRun = true;
    } else if (arg === "--to") {
      to = args[++i];
      if (!to || !/^\d+\.\d+\.\d+$/.test(to)) {
        fail("--to needs an exact version like 1.4.4");
      }
    } else if (["patch", "minor", "major"].includes(arg)) {
      level = arg;
    } else {
      fail(`unknown argument: ${arg}`);
    }
  }
  if (to !== null) {
    level = null;
  }
  return { level, to, dryRun };
}

function fail(message) {
  console.error(`build.mjs: ${message}`);
  process.exitCode = 1;
  const error = new Error(message);
  error.handled = true;
  throw error;
}

function zipEntries(listing) {
  // Only lines of unzip -l's entry table: "  20968  11-16-2026 10:38  name".
  // Header and footer lines ("Archive: ..." can contain spaces) must not match.
  return listing
    .split("\n")
    .map((line) => line.match(/^\s*\d+\s+\d{2}-\d{2}-\d{4}\s+\d{2}:\d{2}\s+(.+?)\s*$/))
    .filter(Boolean)
    .map((match) => match[1]);
}

function readTocVersion() {
  const text = readFileSync(TOC_PATH, "utf8");
  const match = text.match(/^##\s*Version:\s*(\d+)\.(\d+)\.(\d+)\s*$/m);
  if (!match) {
    fail(`no "## Version: X.Y.Z" line found in ${TOC_NAME}`);
  }
  return {
    text,
    version: `${match[1]}.${match[2]}.${match[3]}`,
    parts: [Number(match[1]), Number(match[2]), Number(match[3])],
  };
}

function bumpVersion([major, minor, patch], level) {
  if (level === "major") return `${major + 1}.0.0`;
  if (level === "minor") return `${major}.${minor + 1}.0`;
  return `${major}.${minor}.${patch + 1}`;
}

function writeVersion(toc, newVersion) {
  const updated = toc.text.replace(
    /^(##\s*Version:\s*)(\d+\.\d+\.\d+)\s*$/m,
    `$1${newVersion}`,
  );
  writeFileSync(TOC_PATH, updated);
}

function buildArchive() {
  // Rebuild from scratch so deleted files cannot linger in the archive.
  rmSync(ZIP_PATH, { force: true });
  execFileSync("zip", ["-r", ZIP_PATH, ADDON_NAME, ...EXCLUDES.flatMap((e) => ["-x", e])], {
    cwd: ADDONS_DIR,
    stdio: ["ignore", "pipe", "inherit"],
  });
}

function verifyArchive(newVersion) {
  const names = zipEntries(execFileSync("unzip", ["-l", ZIP_PATH], { encoding: "utf8" }));

  const missing = EXPECTED.filter((name) => !names.includes(name));
  const extra = names.filter((name) => !EXPECTED.includes(name));
  if (missing.length || extra.length) {
    if (missing.length) console.error(`missing: ${missing.join(", ")}`);
    if (extra.length) console.error(`unexpected: ${extra.join(", ")}`);
    fail(`archive contents do not match the AGENTS.md rule: ${ZIP_PATH}`);
  }

  // The .toc inside the zip must carry the new version, not a stale one.
  const zippedToc = execFileSync("unzip", ["-p", ZIP_PATH, `${ADDON_NAME}/${TOC_NAME}`], {
    encoding: "utf8",
  });
  if (!zippedToc.includes(`## Version: ${newVersion}\n`)) {
    fail(`zipped ${TOC_NAME} does not say Version: ${newVersion}`);
  }
}

try {
  const { level, to, dryRun } = parseArgs(process.argv);
  const toc = readTocVersion();
  const newVersion = to ?? bumpVersion(toc.parts, level);

  if (dryRun) {
    console.log(`dry run: ${toc.version} -> ${newVersion} (nothing written)`);
  } else {
    if (newVersion === toc.version) {
      console.log(`version already ${newVersion}; rebuilding archive only`);
    } else {
      console.log(`version ${toc.version} -> ${newVersion}`);
      writeVersion(toc, newVersion);
    }
    buildArchive();
    verifyArchive(newVersion);
    console.log(`ok: ${ZIP_PATH} (${newVersion})`);
  }
} catch (error) {
  // fail() already reported the problem; anything else is a real crash.
  if (!error?.handled) {
    console.error(error);
    process.exitCode ??= 1;
  }
}
