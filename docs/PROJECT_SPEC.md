# Project specification

Hibi (日々), “Small steps, every day.” / “小さな一歩、毎日。”, is a single-user, offline personal life management and growth application. It adapts to evolving routines rather than imposing fixed habits. Android is the only target; the interface is English, currency is IDR, and dates display like 2026年11月26日(木). There is no account or remote authentication.

## Scope and status

Milestones 0 through 7 are accepted by the owner. Milestone 7 passed host formatting, analysis, 326 tests and debug/release builds; current Android integration could not be repeated because the device disconnected. Earlier Android 16 migration and integration checks remain historical results. **Milestone 8 — Legacy text import** is owner-approved and active but is not yet implemented; no supplied historical records have been imported. See PROGRESS.md and HANDOFF.md.

The habit engine supports eight tracking types, dated configuration, schedules, optional templates and historical counter target correction. History provides filtering, private-by-default redaction, Dynamic Normalized Scoring, recording and score coverage, heatmaps, reports and scheduled-occurrence streaks. Finance provides local integer-IDR wallets, income/expense categories, audited transactions, atomic transfers, budgets and reports. Growth provides optional journals, goals, restart-safe focus sessions and opt-in gamification. More provides local App Lock, privacy deletion, reminders, encrypted backup/restore and private-by-default exports. Starter templates are optional; never fabricate real history or user records. See ARCHITECTURE.md for technical details.

The Habit Builder is available from Today and More. Today supports current-day logging, dated lifecycle controls, strictly future version/configuration scheduling and read-only version/audit inspection for all eight configured tracking types (`counter`, `checklist`, `avoidance`, `boolean`, `duration`, `measurement`, `timeOfDay`, `range`), prior-date recovery for eligible counter and checklist records, and read-set-bound historical counter target correction preview/confirmation. Future-start habits show their first configuration for lifecycle management without making them applicable today. An eligible habit can be paused from its initial start date without overwriting the original event; ordinary transitions remain append-only.

## Boundaries

The application must work without internet and use local persistence only. No backend, cloud database, external APIs, Firebase, Supabase, advertising, mandatory authentication, AI analysis, medical diagnosis, religious judgment, or automatic prayer-time or location inference. Rule-based insights must not infer causation. No unauthorized feature or automatic commit, push, publication or release. The approved legacy text import requires review, conflict resolution and explicit confirmation.

The development Android application ID is `com.example.hibi`, a placeholder requiring owner confirmation before public distribution. Local SQLite is not encrypted by this foundation; device security and future app lock are not equivalent to database encryption. See SECURITY_PRIVACY.md.
