---
name: firecrawl-scrape
description: |
  Extract clean markdown with Firecrawl from URLs, including JS-rendered SPAs. Grok Web Search is the default for discovery; use Firecrawl to retrieve/verify cited page bodies, including JS pages or multiple URLs. A simple fetch of a known public official raw-Markdown URL uses ax first; use Firecrawl for fallback. For other single known static URLs, the host's web retrieval tool is fine.
allowed-tools:
  - Bash(~/.agents/skills/firecrawl-cli/scripts/run.sh *)
---

# firecrawl scrape

All `firecrawl …` examples are shorthand: run `~/.agents/skills/firecrawl-cli/scripts/run.sh …` instead (including `--status`). When FIRECRAWL_ENV_ID is set, it uses op run; never retry via a bare CLI or npx on failure.

Scrape one or more URLs. Returns clean, LLM-optimized markdown. Multiple URLs are scraped concurrently.

## When to use

- You have a specific URL and want its content, except a simple one-off fetch from a known public official raw-Markdown URL (ax first; Firecrawl for failure/non-Markdown fallback).
- The page is JS-rendered (SPA), was found via Grok Web Search, or is part of a multi-URL task.
- Step 1 in the [workflow escalation pattern](firecrawl-cli): **scrape** → map → crawl → interact

## Quick start

```bash
# Basic markdown extraction
firecrawl scrape "<url>" -o .firecrawl/page.md

# Main content only, no nav/footer
firecrawl scrape "<url>" --only-main-content -o .firecrawl/page.md

# Wait for JS to render, then scrape
firecrawl scrape "<url>" --wait-for 3000 -o .firecrawl/page.md

# Multiple URLs (each saved to .firecrawl/)
firecrawl scrape https://example.com https://example.com/blog https://example.com/docs

# Get markdown and links together
firecrawl scrape "<url>" --format markdown,links -o .firecrawl/page.json

# Ask a question about the page
firecrawl scrape "https://example.com/pricing" --query "What is the enterprise plan price?"
```

## Options

| Option                   | Description                                                      |
| ------------------------ | ---------------------------------------------------------------- |
| `-f, --format <formats>` | Output formats: markdown, html, rawHtml, links, screenshot, json |
| `-Q, --query <prompt>`   | Ask a question about the page content (5 credits)                |
| `-H`                     | Include HTTP headers in output                                   |
| `--only-main-content`    | Strip nav, footer, sidebar — main content only                   |
| `--wait-for <ms>`        | Wait for JS rendering before scraping                            |
| `--include-tags <tags>`  | Only include these HTML tags                                     |
| `--exclude-tags <tags>`  | Exclude these HTML tags                                          |
| `--redact-pii`           | Redact personally identifiable information from output           |
| `-o, --output <path>`    | Output file path                                                 |

## Tips

- **Prefer plain scrape over `--query`.** Scrape to a file, then use `grep`, `head`, or read the markdown directly — you can search and reason over the full content yourself. Use `--query` only when you want a single targeted answer without saving the page (costs 5 extra credits).
- **Try scrape before interact.** Scrape handles static pages and JS-rendered SPAs. Only escalate to `interact` when you need interaction (clicks, form fills, pagination).
- Multiple URLs are scraped concurrently — check `firecrawl --status` for your concurrency limit.
- Single format outputs raw content. Multiple formats (e.g., `--format markdown,links`) output JSON.
- Always quote URLs — shell interprets `?` and `&` as special characters.
- Naming convention: `.firecrawl/{site}-{path}.md`

## See also

- [grok-search](../grok-search/SKILL.md) — find pages when you don't have a URL (Firecrawl search is prohibited)
- [firecrawl-interact](../firecrawl-interact/SKILL.md) — when scrape can't get the content, use `interact` to click, fill forms, etc.
- [firecrawl-download](../firecrawl-download/SKILL.md) — bulk download an entire site to local files
