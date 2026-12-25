# UI & Design Guidelines for Prorab

Apply these project rules whenever designing, building, or reviewing UI in this repository.

## 1. Spacing Over Cards (Proximity Principle)

Source: https://smagin.fyi/posts/padding-over-cards/

- **Core rule:** *Recursively, internal spacing should be no larger than external spacing* (`internal ≤ external`).
- Prefer proximity (whitespace + typography) over closed regions (cards, bordered boxes, `GroupBox`, nested background pills/containers).
- Cards impose a space tax and cognitive burden ("diving in and out" instead of glancing across items). For a dense 30+ process sidebar, space is critical.
- Reserve enclosed regions (cards/boxes) only when content is genuinely distinct/complex enough that spacing alone cannot separate it (e.g., a primary CTA or a self-contained complex control).

## 2. Popovers Are Avoidable

Source: https://smagin.fyi/posts/popovers/

- Before adding any popover, modal, sheet, or tooltip, first try to place the content directly on screen (inline or in a dedicated layout region/pane).
- If an overlay is unavoidable, prefer **non-modal** presentation (no backdrop blocking the rest of the workspace; e.g., side/bottom panel or attached element that doesn't prevent interacting with the main content).
- **Never nest popovers inside popovers** (at most one tooltip visible at a time). Make nested popovers structurally impossible if feasible.
- Popovers must dismiss cleanly via `Esc`, a dedicated close control, or clicking outside when a backdrop exists.
- Prefer direct visible text/controls over hiding important details exclusively inside tooltips (`.help(...)`) or context menus.

## 3. UI Reference Dictionary & Audit Skill

- For UI design, naming controls, UX copy, design feedback, and **any explicit UI/UX audit**, activate the workspace skill [ui-reference](.agents/skills/ui-reference/SKILL.md) (based on Ilya Birman's dictionary at https://ilyabirman.ru/reference/ and audit method at https://ilyabirman.ru/reference/audit.md).
- Always fetch the live dictionary page when performing an audit, quote entries verbatim with links, and follow the skill's exact output rules.

## 4. Writing Style

- Follow [.agents/rules/writing-style.md](.agents/rules/writing-style.md) when writing plans, design docs, architecture explainers, and technical documentation.
