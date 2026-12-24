<p align="center">
  <img src="FoundryIcon-1024.png" width="120" height="120" alt="Foundry">
</p>

<h1 align="center">Foundry</h1>

<p align="center">Build iPhone apps on your iPhone.</p>

Foundry is a workshop for building IPAs right on the phone. You talk to
Claude Code in the Claude tab, and it drives a full toolchain that runs on
the device: clang, Swift, Rust, meson, cmake, GNU make, and the shims we
wrote to make them work inside an iOS app.

Foundry was used to build Madeira from source, link it, pack the IPA and
install it — with no Mac.

## What is inside

- **Malt tab** (first tab) — the coding agent that talks to any AI provider (OpenAI, Claude, Gemini,
  DeepSeek, OpenRouter, Groq, xAI, Mistral, Qwen, local Ollama/LM Studio, or any OpenAI-compatible
  server). Give it a prompt; it streams replies and runs Foundry's own build tools — `build`,
  `run_command`, `read_file`, `write_file`, `edit_file`, `github_download`, `download` — in an
  agent loop (up to 40 rounds), the same tools the Claude tab's MCP server gives Claude Code.
  Keys live in the device Keychain; providers are edited in the gear on the tab.
- **Claude tab** — the Claude Code terminal (bring your own `claude`).
- **Dev mode** (on by default) — runs compilers and build tools inside the app.
- **Linux machines** — small Linux VMs for tools that need Linux.
- **Engine** — the Henge engine (JIT, memory, devices). See
  [docs/architecture.md](docs/architecture.md).
- **The macOS parts** of Henge are still in the app but moved to the back.

## First steps

**New here?** Start with **[docs/GETTING-STARTED.md](docs/GETTING-STARTED.md)**: install,
add a toolchain, start Claude Code, build your first IPA. The toolchain is not included
(it has Apple parts); **[docs/BUILD-YOUR-TOOLCHAIN.md](docs/BUILD-YOUR-TOOLCHAIN.md)**
shows how to make your own.

**Coming from Henge?** Foundry uses the same package ID as Henge (`com.henge.app`), so it
installs **over** Henge and keeps all of Henge's files: Toolchain,
Toolkit, your Linux machines and Macs stay where they are. Nothing needs
copying.

Claude Code is **not** bundled. If you already had your own `claude`
program in Henge, it is still there.

If anything goes wrong, reinstall the previous release from the Releases page.

## Build helpers

`tools/foundry/` holds the shims we made:

| File | What it does |
|---|---|
| `build-env.sh` | sets up the build environment (paths, GREP/SED/AWK) |
| `ws-pack.py` | packs static libraries (stand-in for `ar`) |
| `archeck.py` | checks archives |
| `henge-windres.py` | Windows resource compiler without spawning tools |
| `readobj_shim.py` | stand-in for llvm-readobj in checks |

All the workarounds are written down in
[docs/BUILD-NOTES.md](docs/BUILD-NOTES.md).

## Credits and license

Foundry is built on [Henge](https://github.com/Leviidev/Henge) by
**Leviidev**. Henge, its engine and running macOS on iPhone are Leviidev's
work. Tomba247 made Foundry: the Linux machines, the coding terminal and
the toolchain for Claude Code.

GPL-2.0-or-later, like Henge. See [LICENSE](LICENSE). The old Henge readme
is kept at [docs/README-henge.md](docs/README-henge.md).
