# Architecture

- Windows: Go + WebView2 (jchv/go-webview2), single exe, config in servers.json next to the exe. Connect = precheck with Go ssh (host key + key login) → built-in terminal (term.go + xterm.js) or `wt.exe` with `ssh`.
- Android: Flutter (mobile/), dartssh2 + xterm.dart.
- Sync: encrypted secret GitHub Gist, same format/merge in sync.go, docs/app/sync.js, mobile/lib/sync.dart.
- Code map + build: see CLAUDE.md.
