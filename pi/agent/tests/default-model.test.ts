import { describe, test } from "bun:test";
import { deepEqual as assertEquals } from "node:assert/strict";
import { resolveLatest } from "../lib/default-model.ts";

const claude = (id: string) => ({ provider: "claude-code", id });

describe("resolveLatest", () => {
  const registry = [
    claude("claude-opus-4-8"),
    claude("claude-opus-5"),
    claude("claude-opus-5-10"),
    claude("claude-opus-5-6"),
    claude("default"),
    { provider: "anthropic", id: "claude-opus-9" },
  ];

  test("picks the newest numeric version of the family from the same provider", () => {
    assertEquals(
      resolveLatest(claude("claude-opus-latest"), registry),
      claude("claude-opus-5-10"),
    );
  });

  test("ignores dated snapshots even when they would sort newer", () => {
    assertEquals(
      resolveLatest(claude("claude-haiku-latest"), [
        claude("claude-haiku-4-6"),
        claude("claude-haiku-4-20250514"),
        claude("claude-haiku-6-1-20251001"),
        claude("claude-haiku-20251001"),
      ]),
      claude("claude-haiku-4-6"),
    );
  });

  test("prefers an explicit minor on equal versions, like sort -V", () => {
    assertEquals(
      resolveLatest(claude("claude-opus-latest"), [
        claude("claude-opus-6"),
        claude("claude-opus-6-0"),
      ]),
      claude("claude-opus-6-0"),
    );
  });

  test("matches the family literally", () => {
    assertEquals(
      resolveLatest(claude("claude.opus-latest"), registry),
      undefined,
    );
  });

  test("returns undefined when no model of the family is registered", () => {
    assertEquals(
      resolveLatest(claude("claude-fable-latest"), registry),
      undefined,
    );
  });

  test("keeps pinned ids and other providers' -latest ids unchanged", () => {
    const other = { provider: "typesafe", id: "jev-latest" };
    assertEquals(
      resolveLatest(claude("claude-opus-5-5"), registry),
      claude("claude-opus-5-5"),
    );
    assertEquals(resolveLatest(other, registry), other);
  });
});
