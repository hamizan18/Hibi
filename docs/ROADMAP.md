# Roadmap

Milestones 0 through 7 are accepted by the owner. **Milestone 8 — Legacy text import** was explicitly approved by the owner on 2026-11-28 and is active. Source review, mapping, preview, confirmation and a transactional importer have synthetic host coverage and limited isolated Android coverage. The guarded Android migration test with a native event remains unrun after an installation refusal; the owner's migration and import remain unverified. The owner requested a handoff to another agent. No owner data has been imported or deleted. See PROGRESS.md and HANDOFF.md. Non-counter backdated correction remains deferred.

| Milestone | Scope | Acceptance summary |
| --- | --- | --- |
| 0 Foundation | Environment, project structure, theme, Riverpod, navigation, Drift, clock, error handling, documentation and foundational tests | Launch on available supported Android device/emulator; navigation, database initialization and persistence verified; analysis and foundational tests pass. Record unavailable checks. |
| 1 Dynamic habits | Builder, categories, tracking types, recurrence, versioning, lifecycle, occurrences, logging, checklist, events, recovery and audit | Dynamic creation; history preserved across changes; no pre-start or pause failures; events persist and corrections auditable after restart. |
| 2 History and analytics | Calendar, filtering, weighted score, coverage, heatmaps, streaks, reports | Deterministic fixtures; proper exclusions and pending; corrections recalculate. |
| 3 Finance | Wallets, opening balances, income, expenses, categories, transfers, budgets, reports | Accurate balances, atomic transfers excluded from income/expense, edits reflected. |
| 4 Journal, goals, focus | Journal, mood, goals, milestones, focus/Pomodoro and history | Persistence, interruption/restart handling and no duplicate linked progress. |
| 5 Gamification | XP ledger, levels, achievements, attributes and reward history | Idempotent rewards, reconciliation, reproducible achievements and privacy exclusions. |
| 6 Privacy, reminders, data | App lock, PIN, biometrics, private controls, local notifications, backup/restore and JSON/CSV/PDF | Supported lifecycle lock, ordinary disclosure protection, valid restore, invalid restore safety, correct reports, documented Android/security limits. |
| 7 Finalization | Regression, migrations, accessibility, performance, UI, release configuration and documentation | Approved requirements implemented or explicitly deferred; no known critical data loss; required tests pass; release build verified where possible. |
| 8 Legacy text import | Offline parsing, source mapping, conflict resolution, preview, confirmation, atomic import and reconciliation | Review exact mappings, duplicates and unknowns; preserve existing data; validate and test atomicity, idempotency, privacy and derived-state reconciliation before any device import. |

Milestone 8 must not fabricate missing values or timestamps. Device import requires inspecting the target data, a fresh preview and explicit confirmation. A recoverable backup is the default; this owner explicitly declined one and authorized replacing all existing test data on this device, only after a tested atomic replacement and fresh confirmation. No commit, push, publication or release without owner permission.
