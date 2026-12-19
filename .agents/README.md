# `.agents/` Workspace Guide

This directory gives AI coding agents structured context about **`myipo`**, its architectural direction, API contracts, known bugs, and project rules.

## Directory Layout

```text
AGENTS.md                               # Root entry point loaded by agents automatically
.agents/
├── README.md                           # This guide
├── project/
│   ├── architecture.md                 # Implemented foundation, known bugs, target architecture
│   ├── roadmap.md                      # 4-sprint prioritized checklist (Sprint 1 -> Sprint 4)
│   └── meroshare-api.md                # Clean-room MeroShare & CDSC endpoint/behavior reference
└── rules/
    ├── security-and-clean-room.md      # Always-on security, privacy & clean-room rules
    └── flutter-conventions.md          # Model-decision Dart/Flutter/Android coding conventions
```

## Keeping Docs Current
When completing a task or sprint:
1. Check off finished items in [`project/roadmap.md`](project/roadmap.md).
2. Remove resolved bugs from the **Known Bugs & Technical Debt** section in [`project/architecture.md`](project/architecture.md) and update the **Current Foundation** section to reflect reality.
3. Update [`project/meroshare-api.md`](project/meroshare-api.md) if any CDSC/MeroShare endpoint payload or response behavior changes during live verification.
4. Keep every file concise and never commit `.env` values, real BOIDs, CRNs, PINs, passwords, or private signing keys.
