# X3-0 — Toolchain licences, sizes and redistribution (PRE-7)

**Date:** 2026-12-17. **Feeds:** CONT-0 (pandoc, Hunspell, PDF engine), PROD-0 (ffmpeg, OpenSCAD, STEP→glTF), WALK-0 /
PRE-13 (headless WebKit, a short note only; the full choice is `x9-0-browser.md`). **Review:** OWN-21.
**Legend:** **[V]** = read at the source today. **[M]** = from memory or a search snippet only; verify before CONT-5 pins it.
Sizes are compressed download sizes for macOS arm64 unless marked "installed". Nothing was downloaded or installed.

## Summary

1. **Bundle nothing; install on demand.** Spec §8.3.5 already says this, and the facts support it. Every tool below
   runs as a separate process (argv, files, stdin/stdout). Brahma never conveys the binary: the engine downloads it from
   upstream after an owner ask, or finds a user-installed copy. That keeps Brahma's Apache-2.0 distribution free of
   GPL/LGPL obligations (see "Apache-2.0 app that bundles nothing").
2. **PDF without LaTeX:** pandoc 3.x with `--pdf-engine=typst`. Typst is Apache-2.0, a single binary, about 14 MB.
   BasicTeX installs into `/usr/local/texlive` (admin rights), so it does not fit `<home>/toolchains/`. wkhtmltopdf is
   archived.
3. **Hunspell has no official macOS binary.** The engine builds it from the source tarball (about 1.2 MB), or uses
   Homebrew's. Dictionary licences vary (en_US permissive; en_GB LGPL; de_DE GPL; fr MPL-2.0; es tri-licence). Show the
   licence per dictionary on the ask card.
4. **ffmpeg has no official macOS arm64 binary.** The practical source is martin-riedl.de: signed zips, notarized pkgs,
   SHA-256 published. Those builds are **GPL-2.0-or-later** (they include x264/x265). Homebrew's is GPL-3.0-or-later. An
   LGPL-only build would have to be built by us. Because Brahma does not redistribute it, a GPL build is acceptable.
5. **OpenSCAD stable (2021.01) is Intel-only, and its Homebrew cask has been disabled since 2026-09-01.** Only the
   universal development snapshots run natively. Pinning a snapshot is an owner decision.
6. **STEP→glTF has no ready macOS arm64 CLI.** Options, smallest first: the CadQuery-OCP wheel (about 63 MB plus a
   Python runtime) with a small conversion script; OCCT built through Homebrew; occt-import-js (WASM, LGPL-2.1) in
   WKWebView, with Brahma writing the glTF; FreeCAD headless as a heavy fallback (about 606 MB DMG).

## Per tool

| Tool | Licence (SPDX) | Latest (date) | macOS arm64 artifact | Download | Homebrew | Notes |
|---|---|---|---|---|---|---|
| **pandoc** | GPL-2.0-or-later [V]. Parts are BSD-3/MIT/WTFPL; the effective licence stays GPL-2+ | 3.15, 2026-12-17 [V] | `github.com/jgm/pandoc/releases/download/{v}/pandoc-{v}-arm64-macOS.zip` (also `.pkg`) [V] | 46.5 MB zip [V]; about 150–200 MB installed [M] | `pandoc` 3.14, GPL-2.0-or-later [V] | Default PDF engine is pdflatex. `--pdf-engine` accepts typst, tectonic, weasyprint and others [V]. Signing and notarization undocumented [M] |
| **typst** (PDF engine) | Apache-2.0 [V] | 0.15.1, 2026-07-17 [V] | `github.com/typst/typst/releases/download/v{v}/typst-aarch64-apple-darwin.tar.xz` [V] | 14.4 MB [V] | `typst`, Apache-2.0 [V] | **Recommended** PDF engine. Templates via pandoc's typst writer |
| tectonic (alternative) | MIT [V] | 0.17.0, 2026-07-27 [V] | `tectonic-{v}-aarch64-apple-darwin.tar.gz` [V] | 21.7 MB [V], plus TeX bundle downloads on first run (hundreds of MB, mixed TeX licences) [M] | `tectonic`, MIT [V] | Fetches over the network at build time, which does not suit sandboxed editions without a pre-seeded cache |
| BasicTeX (not recommended) | TeX Live mix (LPPL, GPL, PD) [M] | 2026.0301 [V] | `mirror.ctan.org/systems/mac/mactex/mactex-basictex-20260301.pkg` [V] | about 134 MB [M]; 400–500 MB installed [M] | cask `basictex` [V] | `.pkg` into `/usr/local/texlive/2026basic`, which needs admin rights [V] |
| wkhtmltopdf (rejected) | LGPL-3.0 [V] | 0.12.6, 2020-06-11 [V] | Intel-only pkg [V] | — | cask gone (404) [V] | Repository archived 2023-01-02. The project warns against untrusted HTML [V] |
| **Hunspell** | MPL-1.1 OR GPL-2.0-or-later OR LGPL-2.1-or-later [V] | 1.7.6, 2026-10-26 [V] | **none**: source tarball only [V] | 1.2 MB source [V]; library about 1 MB [M] | `hunspell` 1.7.6; ships no dictionaries [V] | The engine builds it (needs a compiler: an owner ask), or Brahma uses Homebrew's |
| Dict en_US (SCOWL) | permissive MIT/BSD-like; keep notices [V] | 2020.12.07 [V] | LibreOffice `dictionaries` repo [V] | about 0.5–1 MB [M] | — | Attribution in docs/about. No endorsement use of the Princeton/Kuenning names [V] |
| Dict en_GB | LGPL (v3 text added in 2019) [V] | 2025-02-23 [V] | same repo | small [M] | — | Copyleft at file level. Fine as data loaded by Hunspell |
| Dict de_DE (frami/igerman98) | GPL-2.0-only OR GPL-3.0-only [V] | — | same repo | small [M] | — | Hyphenation/thesaurus files carry other licences [M] |
| Dict fr_FR (Grammalecte) | MPL-2.0 [V] | 7.0 (ext. 7.7) [V] | same repo | small [M] | — | |
| Dict es (RLA-ES) | GPL-3.0+ OR LGPL-3.0+ OR MPL-1.1+ [V] | — | same repo | small [M] | — | |
| **ffmpeg + ffprobe** | LGPL-2.1-or-later by default. `--enable-gpl` makes it GPL; `--enable-version3` makes it (L)GPL-3; `--enable-nonfree` makes it non-redistributable [V/M] | 9.1, 2026-11-20 [V] | **no official binaries** [V]. martin-riedl.de: `ffmpeg.martin-riedl.de/download/macos/arm64/{ts}_{v}/{ffmpeg,ffprobe}.zip`, signed zip, notarized pkg, SHA-256 shown [V] | about 25–80 MB per binary [M] | `ffmpeg` 9.1, **GPL-3.0-or-later** (x264, x265, version3) [V] | martin-riedl builds are GPL-2.0-or-later, redistributable [V]. evermeet.cx is Intel-only [V]. Patents: H.264/HEVC/AAC pools exist; FFmpeg's legal page disclaims [V/M]. ffprobe is a separate small download [V] |
| **OpenSCAD** | GPL-2.0 with a CGAL linking exception [V]. CGAL is GPL-3+, so binaries may be effectively GPL-3 [M] | stable 2021.01 (Intel only) [V]; snapshot 2026.12.14 universal, macOS ≥ 12 [V] | `files.openscad.org/snapshots/OpenSCAD-{date}.dmg` [V] | about 30–60 MB [M] | cask `openscad` **disabled 2026-09-01** (fails Gatekeeper, needs Rosetta) [V]; cask `openscad@snapshot` works [V] | GPG-signed; notarization undocumented [V]. A DMG needs mounting: install by `hdiutil attach` + copy, inside the engine's sandbox |
| **OCCT** (STEP reader, glTF writer) | LGPL-2.1 + Open CASCADE Exception 1.0 [V]. Homebrew field says `LGPL-2.1-only` [V] | 8.0.2, 2026-11-22 [V]; Homebrew `opencascade` 7.9.3 [V] | **no macOS binaries** (Windows only) [V] | 100–200 MB installed [M] | `opencascade` [V] | DRAW `ReadStep`/`WriteGltf` command names unverified [M] |
| CadQuery-OCP | Apache-2.0 bindings; the wheel bundles OCCT (LGPL-2.1 + exception) [V/M] | cadquery-ocp 8.0.1.1.0 [V] | `cadquery_ocp-8.0.1.1.0-cp31x-macosx_11_0_arm64.whl` [V] | about 63 MB [V] plus a Python runtime [M] | — | **Recommended converter base**: a 30-line script `STEPCAFControl_Reader` → `RWGltf_CafWriter` [M] |
| Mayo (MayoConv) | BSD-2-Clause; links OCCT and Qt (LGPL-3) [V/M] | 0.10.0, 2026-07-03 [V] | **none for macOS** (Windows/Linux only) [V] | Linux AppImage 47–50 MB [V] | — | Usable in the Linux VM (X8a) if the converter runs there |
| FreeCAD (`FreeCADCmd`) | LGPL-2.x [V/M] | 26.3, 2026-12-03 [V] | `FreeCAD_{v}-macOS15-arm64.dmg` [V] | **about 606 MB** [V]; over 1.5 GB installed [M] | cask `freecad` [V] | Fallback only |
| occt-import-js | LGPL-2.1 [V] | — | WASM, no native binary [V] | about 7–10 MB [M] | — | Outputs three.js JSON meshes, **not glTF** [V]; Brahma writes the glTF |
| **Headless WebKit** (X9) | WKWebView: system framework, nothing to track. Playwright: Apache-2.0; WebKit LGPL-2.1/BSD-2 [V/M] | Playwright 1.66.0 (2026-12-10), WebKit 27.2 rev 2413 [V] | WKWebView: none. Playwright: `cdn.playwright.dev/.../webkit/{rev}/webkit-mac-{14,15,26}-arm64.zip` [V] | 0 / about 70–90 MB zip [M] | no cask [V] | WKWebView in-process (`takeSnapshot`, `createPDF`) needs no download. See `x9-0-browser.md` |

**No-download alternatives on macOS:** `NSSpellChecker` (AppKit) for spelling and AVFoundation for media metadata
(MP4/MOV/M4A, H.264/HEVC/AAC; not MKV/WebM) [M]. Both are macOS-only, so they cannot run inside the Linux VM or a
`.git`-free sandboxed check on Linux. The kit must give the same result through Hunspell/ffprobe, or mark the check
platform-specific.

## Apache-2.0 app that bundles nothing: what is allowed

| Action | Allowed? | Basis |
|---|---|---|
| Run a GPL/LGPL CLI as a separate process (argv, files, pipes) | Yes. Separate programs; Brahma's licence is unaffected | FSF GPL FAQ #MereAggregation ("pipes, sockets and command-line arguments are communication mechanisms normally used between two separate programs"), #GPLPlugins (fork/exec) and #NFUseGPLPlugins [V] |
| Download the upstream binary at the user's request into a per-user directory | Yes. The user obtains it from upstream; Brahma conveys nothing, so it has no source-offer duty | GPL-2 §3 applies only to whoever distributes [M; my reading, not legal advice] |
| Tell users to `brew install …` and detect the result | Yes | as above |
| Mirror or re-host a GPL binary (our CDN, our release assets) | **Avoid.** It triggers GPL §3: ship the source or a written offer, plus the exact configure line for ffmpeg | FFmpeg legal checklist [V] |
| Link libhunspell or OCCT into Brahma's own process | Possible under LGPL/MPL file-level terms (dynamic linking, notices). Bundling them would then need those notices. **Prefer exec** | FSF FAQ; OCCT exception [V] |
| Ship code under GPL-2-only in the Apache-2.0 repo | No: incompatible (Apache-2.0 → GPL-3 one way only; the FSF never considered it GPL-2-compatible) | apache.org/licenses/GPL-compatibility.html [V] |
| Use GPL tools only for optional features | ASF policy allows it for ASF projects ("only needed for optional features", with user instructions). It binds only ASF projects but matches this design | apache.org/legal/resolved.html #optional, #category-x [V] |

**Recommendations for the toolchain registry (CONT-5):**

- One record per tool: `id`, `version`, `url`, `sha256`, `licence` (SPDX), `licenceUrl`, `sourceUrl`, `size`,
  `installedSize`.
- The ask card shows the licence, the size, the upstream URL and "Brahma does not redistribute this".
- Store the licence text in `<home>/toolchains/<id>/<version>/LICENSE`, fetched from upstream with the binary.
- Prefer signed/notarized artifacts. Otherwise verify the SHA-256 and run the binary only inside the check sandbox.
  Gatekeeper quarantine does not apply to files the engine writes itself, so the sandbox is the control [M].

## Open questions for the owner

1. Typst as the default PDF engine (and no LaTeX)? It changes how PDFs look: pandoc's typst template, not LaTeX.
2. ffmpeg: accept a GPL-2+ third-party build (martin-riedl.de) installed on demand, or require Homebrew's (GPL-3+)? Should
   we also ever build an LGPL-only one? (Not needed while nothing is bundled.)
3. OpenSCAD: pin a development snapshot (the only native arm64 build), or run OpenSCAD in the Linux VM (X8a), where
   distro packages exist?
4. STEP→glTF: a Python runtime for CadQuery-OCP is a new toolchain dependency. Alternatively, run the converter in the
   Linux VM with Mayo's AppImage, or use occt-import-js in WKWebView.
5. Hunspell: the engine builds it from source (needs Xcode Command Line Tools) vs. "install with Homebrew" as the human
   task?

## Unverified items to check before pinning

Installed sizes throughout; the exact BasicTeX size; whether `--enable-nonfree` really means non-redistributable; the
HEVC/AAC pool specifics; OpenSCAD "or later" wording in headers and the CGAL GPL-3 effect; the XDEDRAW glTF command;
WebKit component licences in Playwright builds; FreeCAD's exact LGPL version; Mayo's Qt licence; NSSpellChecker language
coverage; signing/notarization for pandoc, typst, tectonic and the OpenSCAD snapshots; osxexperts.net (DNS failed today).

## Sources (read 2026-12-17 unless marked)

pandoc: github.com/jgm/pandoc COPYRIGHT and releases/latest; pandoc.org/installing.html; pandoc.org/MANUAL.html;
formulae.brew.sh/formula/pandoc. typst: github.com/typst/typst LICENSE and releases/latest; formulae.brew.sh/formula/typst.
tectonic: github.com/tectonic-typesetting/tectonic releases/latest; formulae.brew.sh/formula/tectonic. BasicTeX:
formulae.brew.sh/cask/basictex; ctan.org/texarchive/systems/mac/mactex (search snippet only). weasyprint:
formulae.brew.sh/formula/weasyprint. wkhtmltopdf: github.com/wkhtmltopdf/wkhtmltopdf; wkhtmltopdf.org/downloads.html.
Hunspell: github.com/hunspell/hunspell (README, COPYING.MPL, releases/latest); formulae.brew.sh/formula/hunspell.
Dictionaries: github.com/LibreOffice/dictionaries (`en/README_en_US.txt`, `en/README_en_GB.txt`,
`de/README_de_DE_frami.txt`, `fr_FR/dictionaries/README_dict_fr.txt`, `fr_FR/package-description.txt`,
`es/README_hunspell_es.txt`). ffmpeg: ffmpeg.org/legal.html; ffmpeg.org/download.html; evermeet.cx/ffmpeg;
ffmpeg.martin-riedl.de (and its build.sh on gitlab.com/martinr92/ffmpeg); formulae.brew.sh/formula/ffmpeg and
homebrew-core `Formula/f/ffmpeg.rb`. OpenSCAD: github.com/openscad/openscad COPYING; openscad.org/downloads.html;
formulae.brew.sh/cask/openscad and `openscad@snapshot`. OCCT: github.com/Open-Cascade-SAS/OCCT releases/latest and
`OCCT_LGPL_EXCEPTION.txt`; formulae.brew.sh/formula/opencascade. Mayo: github.com/fougue/mayo (LICENSE.txt,
releases/latest). CadQuery: pypi.org/project/cadquery-ocp, pypi.org/project/cadquery. FreeCAD:
github.com/FreeCAD/FreeCAD releases/latest and LICENSE; formulae.brew.sh/cask/freecad. occt-import-js:
github.com/kovacsv/occt-import-js. Playwright: github.com/microsoft/playwright (`browsers.json`, registry `index.ts`,
releases/latest). Licensing: gnu.org/licenses/gpl-faq.html (#MereAggregation, #GPLPlugins, #NFUseGPLPlugins,
#GPLInProprietarySystem); apache.org/legal/resolved.html (#category-x, #category-b, #optional, #prohibited, #platform);
apache.org/licenses/GPL-compatibility.html.
