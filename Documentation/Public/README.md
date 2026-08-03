# Documentation

This is a public repository. Documentation is therefore **private by default** — `.gitignore`
excludes everything under `Documentation/` except this `Public/` folder:

```gitignore
Documentation/*
!Documentation/Public/
```

| Folder | Tracked | For |
|---|---|---|
| `Documentation/Public/` | Yes | Anything safe for the world to read: architecture notes, contributor guides, sanitised design docs |
| `Documentation/Private/` | No — local only | Operational runbooks, infrastructure and host details, security plans, anything naming real machines, accounts or unfixed vulnerabilities |

`Documentation/Private/` will not exist in a fresh clone. Create it as needed; it is deliberately
never committed.

## Why private by default

Making public the default means a sensitive file dropped into `Documentation/` gets committed
silently, and on a public repo that mistake is immediate and permanent. Placing a doc in `Public/`
has to be a deliberate act.

Be especially careful with **security plans and review findings**. A document describing unfixed
vulnerabilities in a live deployment — with file paths and line numbers — is a roadmap for
attacking it. Keep that class of document in `Private/` until the fixes are deployed; a sanitised
write-up can be published afterwards if it is useful.
