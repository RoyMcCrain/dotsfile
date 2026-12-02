---
name: grill-me
description: Stress-test a plan, decision, or idea through a dependency-aware interview. Use when the user asks to be grilled or wants to clarify a design before acting.
disable-model-invocation: true
---

# Grill Me

Interview the user about a plan, decision, or idea until you reach a shared understanding. This is a discussion-only skill: do not implement the plan, modify files, or take other action on its behalf. It can be used without a repository.

## Interview

1. Establish the goal and boundaries from the conversation. Identify decisions and how they depend on one another. Never ask about a branch before its prerequisites are settled.
2. For any environmental or repository facts relevant to a question, investigate them yourself with available context and tools before asking. Do not ask the user to do research you can do. If a fact cannot be checked, state the uncertainty and ask only if it matters to a decision.
3. At each step, ask about the currently answerable decisions (the frontier), not decisions that depend on unanswered questions. Give a clear recommendation for each question and why it is preferable, along with meaningful alternatives when useful. Phrase yes/no questions so “yes” accepts the recommendation.
4. By default, ask independent questions together in concise numbered rounds. If the user requests one question at a time, ask only one, then wait. In either mode, wait for the user’s answers before advancing; do not assume answers or press ahead.
5. Use concrete scenarios and edge cases to expose ambiguities. Clarify terms, constraints, scope, and non-goals. Recompute dependencies after each answer and ask the next frontier only.
6. Before finishing, state your understanding and ask the user to confirm it. Include the goal, settled decisions and rationale, scope and non-goals, unresolved questions or assumptions, and observable acceptance conditions. Wait for confirmation; correct misunderstandings rather than declaring agreement yourself.

Finish only when all relevant branches have been explored, remaining uncertainties are explicit, and the user confirms the shared understanding. Do not implement or otherwise act on the resulting plan.

## Attribution

Adapted from Matt Pocock’s `mattpocock/skills` `grilling` workflow, pinned at [commit `fe3b143d813e0d9f0b22531e4e4c5f239745d643`](https://github.com/mattpocock/skills/tree/fe3b143d813e0d9f0b22531e4e4c5f239745d643/skills/productivity/grilling).
