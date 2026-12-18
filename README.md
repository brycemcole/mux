# Mux

Native iOS SSH and tmux client I built so I can run and check on CLI coding agents (Claude Code, Codex, `agy`, etc.) from my phone without fighting a cramped mobile terminal. It discovers my Mac, Mac mini, and Raspberry Pi over Bonjour or Tailscale, manages Ed25519 keys in Keychain, and lets me jump between tmux sessions cleanly.

Built around SwiftTerm with proper scrollback and a custom accessory bar (`Esc`, `Tab`, `Ctrl`, `Opt`, `^C`), plus image uploads to remote hosts and Lock Screen Live Activities / notifications when an agent finishes a run.

<p>
  <img src="docs/screenshots/terminal.png" width="240" alt="Mux terminal" />
  <img src="docs/screenshots/devices.png" width="240" alt="Mux devices" />
  <img src="docs/screenshots/settings.png" width="240" alt="Mux settings" />
</p>
