---
description: Writing style for plans, design docs, and technical documentation
trigger: always_on
alwaysApply: true
---

# Writing Style

Follow these conventions when writing plans, design docs, architecture explainers, and technical documentation.

## Formatting and highlighting

- Avoid bold in prose, bullet lists, and tables. Bold is acceptable only for the defined term at the start of a glossary entry. Do not use bold lead-in bullets or `Topic:` prefixes on bullets.
- Introduce domain terms in a short glossary when a doc uses several of them, then write them as plain capitalized text such as Process Tab, Active Pane, Program Status, or Rolling Log. Stick to the glossary terms consistently instead of inventing synonyms later in the doc.
- Use inline code backticks only for literal syntax: field names, flags, wire values, topics, commands, and file paths such as `exit_code: 1`, `build_error`, or `control.sock`.
- Do not wrap Markdown blockquotes (`>`) in outer quotation marks (`""`). For attributed quotes from specs or external documents, use `<figure>`, `<blockquote>`, and `<figcaption><cite>...</cite>, page ...</figcaption>`.

## Structure

- Prefer linear prose in short paragraphs of 2 to 4 sentences with one idea per paragraph over bullet-list outlines. Use lists when enumerating discrete items, requirements, or open questions.
- Do not split one set of conditions across a bullet list and a follow-up paragraph. Put all items in the same list.
- Use component or tool names in prose and diagrams such as Prorab, `libghostty-vt`, and Foreman. Keep target and directory names for the code pointers section at the end.
- Keep file paths, class names, and raw implementation flags out of the narrative. When specific fields or flags matter to the explanation, list them once in a short Key fields section and write the rest of the doc in plain domain language such as "when a watcher reports a build error" or "background processes". Group file paths in a short Code pointers section at the end.
- Prefer a Mermaid `sequenceDiagram` with vertical lifelines over a dense paragraph when describing multi-component request chains. Avoid semicolons inside `Note` lines because Mermaid parses `;` as a statement separator.
- Keep table cells short, from a few words to one brief clause, so rows scan easily. Put explanations in surrounding prose. For gap or coverage summaries, prefer two columns such as `Scenario` and `What's missing`, leaving cells blank where nothing is missing.
- When a section walks through scenarios that map back to a common set of failure modes, number the failure modes up front and refer to them by number below.
- Link to existing internal reference docs instead of enumerating lists inline. List external source documents by filename or title, without local machine paths.

## Tone

- State facts plainly. Skip filler emphasis and editorializing such as "actually", "big gap", "subtle", "sharpest constraint", or "single highest-leverage".
- Avoid unasked juxtapositions such as "X rather than Y". State what the system does directly unless a contrast is needed.
- Avoid parentheses, em-dash asides, and inline `for example` clauses in prose. Untangle dense sentences into short separate sentences.
- Do not count items when listing them or introducing a section such as "across three targets", "one missing concept", "the first gap", or "a few other rules". Write "across ProrabCore, ProrabApp, and ProrabCLI", "Here is a gap", or "Other rules".
- Drop self-evident statements, such as explaining that separate modules each own a slice of the system.

## Open questions

- Keep open questions genuinely open. Do not bake two suggested answers into the question such as "should we do A or B?".
- Keep the concrete constraint or edge case visible instead of turning the question into a vague prompt.

Bad:

- Notification spam: should desktop alerts use a fixed delay or stay muted after CLI restarts?
- Resource thresholds: how should CPU and memory anomalies be detected and configured?

Good:

- A coding agent editing files triggers rapid `tsc` rebuilds and `prorab restart` calls. What settling rule keeps desktop notifications quiet during active edits while still alerting on persistent failures and `OSC 7501` prompts?
- A Rails or Node watch process legitimately spikes CPU during initial boot and asset compilation. If we add an anomaly resource indicator across child process trees, how do we distinguish a runaway loop or memory leak from normal build spikes?
