# SSH Servers — spec

## Goal
One-click SSH into your servers from Windows and Android, without .bat files or typing commands. Tool is universal (not tied to Sadeq's own servers).

## Users
Sadeq first; public download on corenetbase.com/SSH-Servers/.

## Features
- Windows: server cards, built-in terminal (tabs, side by side), Windows Terminal option, split/tab multi-open, run one command on many servers, passwordless login (key install), host-key-change handling, SFTP file manager, Gist sync, self-update.
- Android: built-in SSH terminal, own key per phone, TOFU host keys, sync, update check.
- Web (docs/app/): PWA server list with sync.

## Roadmap
- SFTP on Android (later; Windows only for now)
- Windows app installs each phone's public key on the servers it can reach (idea, not started)
