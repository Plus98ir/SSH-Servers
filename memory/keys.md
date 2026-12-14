# Keys and secrets (never the secret itself)

- Android signing key: PKCS12 `%USERPROFILE%\.android-keys\ssh-servers.p12` + `ssh-servers-keystore.txt` (password). Also in repo secrets KEYSTORE_BASE64 / KEYSTORE_PASSWORD / KEY_ALIAS. Never regenerate (installed apps could not update). Backup: only on the PC + GitHub secrets.
- GitHub OAuth App "SSH Servers" (owner Plus98ir, id 4003993): public Client ID in sync.go (`githubClientID`), no client secret used (device flow).
- User sync links (`#g=&k=&t=`) carry the Gist token + AES key: live only in each device's servers.json / app storage, never in git.
