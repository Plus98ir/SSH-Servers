# Handle a changed host key inside the app
**Status:** active

**Decision:** When a server is rebuilt the app must handle the changed host key itself — no remembering `ssh-keygen -R`.

**Why:** Servers get rebuilt often; manual known_hosts edits are slow.

**Alternatives:** Tell the user to run ssh-keygen -R.

**Who asked:** Sadeq
