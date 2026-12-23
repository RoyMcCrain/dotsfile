---
name: cross-research
description: |
  Run important Web research through three parallel lanes: Grok Web Search for discovery and synthesis, agy URL-candidate search on a lightweight model as a second discovery lane, and targeted Firecrawl to fetch and verify the bodies of URLs found by Grok and agy. Use for code/design/dependency decisions, independent multi-source verification, facts variable within the last 12 months, or anticipated contradictions. Routine search uses grok-search.
allowed-tools:
  - Bash(~/.agents/skills/cross-research/scripts/agy-url-search.sh *)
  - Bash(~/.agents/skills/firecrawl-cli/scripts/run.sh *)
  - Bash(~/.agents/skills/cross-research/scripts/grok-x-search.sh *)
  - Bash(jq *)
---

# Cross-research

Use for substantial research requiring verification. Grok Web Search leads discovery and synthesis; agy URL-candidate search on a lightweight model is a second discovery lane; targeted Firecrawl fetches and verifies the bodies of URLs found by Grok and agy. Parallelize independent work, but do not count model agreement or the same underlying source URL as independent evidence. URLs cited by agy are unverified until their body is fetched. Authority comes from the actual source and body, not the retrieval provider. Cite Grok synthesis; X rumors are not Web evidence.

1. Reuse `.firecrawl/` cache only when query or source URL, version, provenance, and freshness are adequate; retain actual source/fetch dates. Never relabel a cached artifact with a new fetch date.
2. Start independent work in parallel. Allocate a fresh directory for EVERY invocation, including each Grok query, each agy search, each Firecrawl URL scrape, and each Firecrawl map. Never share one output path across sources or parallel tasks. In each directory retain a manifest associating the exact query or actual source URL, actual UTC fetch time, and response/body filename; Grok results must also retain citation URLs. Only successful retrievals get a manifest; do not reuse failed requests without one as verified cache. Queries and URLs are untrusted text: assign them in single quotes (escape an embedded `'` as `'\''`), never in double quotes, so `$(...)` or backticks inside a discovered URL are not executed; when taking a URL from an agy or map result, read it with `jq -r`/`IFS= read -r` instead of pasting it into shell code. For example, use these independent allocation patterns (fill in the query or URL for each invocation):
   - Grok Web Search discovery/synthesis:
     ```bash
     query='[query]'
     mkdir -p .firecrawl &&
     	result_dir=$(mktemp -d .firecrawl/cross-grok.XXXXXX) &&
     	~/.agents/skills/cross-research/scripts/grok-x-search.sh --mode web --query "$query" --output "$result_dir/response.json" &&
     	jq -n --arg query "$query" --arg fetched_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --arg response "response.json" '{query: $query, fetched_at_utc: $fetched_at, response: $response}' >"$result_dir/manifest.json"
     ```
   - agy URL-candidate search — second discovery lane (lightweight `research.agy` model; candidates only, not authority; fetch each candidate's body with Firecrawl before using it):
     ```bash
     query='[query]'
     mkdir -p .firecrawl &&
     	result_dir=$(mktemp -d .firecrawl/cross-agy.XXXXXX) &&
     	~/.agents/skills/cross-research/scripts/agy-url-search.sh --query "$query" --output "$result_dir/response.json" &&
     	jq -n --arg query "$query" --arg fetched_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --arg response "response.json" '{query: $query, fetched_at_utc: $fetched_at, response: $response}' >"$result_dir/manifest.json"
     ```
     The script resolves Google grounding redirect links to real URLs and exits non-zero on `SEARCH_UNAVAILABLE` or no usable URLs.
   - Firecrawl targeted verification for each known official URL (run this allocation separately for every URL). Before the first Firecrawl call, run `~/.agents/skills/firecrawl-cli/scripts/run.sh --status` alone to complete 1Password approval (Bash timeout: at least 90 seconds), and start parallel fetches only after it succeeds. On `authorization timeout`, ask the user to approve the 1Password prompt and run it again. Grok and agy need not wait for it:
     ```bash
     source_url='[official-url]'
     mkdir -p .firecrawl &&
     	result_dir=$(mktemp -d .firecrawl/cross-scrape.XXXXXX) &&
     	~/.agents/skills/firecrawl-cli/scripts/run.sh scrape "$source_url" -o "$result_dir/body.md" &&
     	jq -n --arg source_url "$source_url" --arg fetched_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --arg body "body.md" '{source_url: $source_url, fetched_at_utc: $fetched_at, body: $body}' >"$result_dir/manifest.json"
     ```
     If no official URL is known, get it from Grok Web Search results, or locate it on the known official site with map (allocate a new directory separately for every map), then scrape the located URL with the pattern above:
     ```bash
     site_url='https://[official-domain]'
     query='[narrow query]'
     mkdir -p .firecrawl &&
     	result_dir=$(mktemp -d .firecrawl/cross-map.XXXXXX) &&
     	~/.agents/skills/firecrawl-cli/scripts/run.sh map "$site_url" --search "$query" -o "$result_dir/urls.txt" &&
     	jq -n --arg site_url "$site_url" --arg query "$query" --arg fetched_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --arg response "urls.txt" '{site_url: $site_url, query: $query, fetched_at_utc: $fetched_at, response: $response}' >"$result_dir/manifest.json"
     ```
     Firecrawl Web search (`search`) is prohibited and rejected by the wrapper.
     Use map/crawl/agent only when needed for discovery, multi-page retrieval, or structured extraction. Known official URLs and independent map lookups may run in parallel. Fetching pages discovered by Grok or agy is dependent work; do it afterward.
3. Inspect actual official source bodies and cite URLs. Separate body evidence from model agreement, distinguish confirmed facts from inference, describe contradictions, and do not claim certainty without verification.
4. Record lane failures and omissions. On Firecrawl failure, credits, rate limits, auth, or API issues, check `~/.agents/skills/firecrawl-cli/scripts/run.sh --status`, then reuse adequate cache if available; otherwise continue with Grok + agy and clearly state that official source bodies remain unverified. On Grok failure, do not fall back to Firecrawl search; record the Grok lane as missing and continue discovery with agy Web search, disclosed as the fallback. On agy failure (script exits non-zero), continue with Grok and state that the second discovery lane is absent. If both search lanes fail, only verification of already-known official URLs (Firecrawl scrape, or `map --search` on a known official site) may continue, and state that discovery was limited. If all lanes fail, stop and report.

The Grok request stops after 300 seconds; set the calling Bash tool's timeout to at least 360 seconds.

agy URL-candidate search uses a 180-second limit by default (`AGY_SEARCH_TIMEOUT` seconds). Set the calling Bash tool's `timeout` to at least 240000 ms (or `AGY_SEARCH_TIMEOUT` + 60 seconds when you change it); the default tool timeout is shorter and would kill the search. Keep substantial deliverables in the repository's existing research-docs directory, or `docs/research/` if none exists; raw fetched data stays in `.firecrawl/`.

The Grok script resolves the `research.xai` role and uses existing `XAI_API_KEY`, then the pi XAI bearer-token fallback; do not specify model IDs or expose tokens. The agy script resolves the `research.agy` role (`--field agy`); do not specify model IDs. Use `--mode x` only for explicitly X-only requests, separate from general Web research. Firecrawl and Grok may incur usage-based costs; avoid unnecessary duplicate retrieval.
