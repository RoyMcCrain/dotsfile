# Browser Automation Routing

- **GitHub PR screenshot attachments**: Upload requested screenshots with the
  installed `gh` CLI using `gh pr create ... --attach <file>` or
  `gh pr edit <number> --attach <file>`. Do not use cmux-browser or Playwright to
  open GitHub for upload. This exception is for uploading only: `cmux-browser`
  remains preferred for application UI inspection and capturing screenshots.
  If CLI attachment is unavailable or fails, report the issue; do not silently
  fall back to browser upload. Use browser upload only when the user explicitly
  requests it.
- MUST prefer the `cmux-browser` skill for routine UI inspection, screenshots,
  navigation, form interaction, and data extraction when running inside cmux and
  WKWebView capabilities are sufficient.
- MUST prefer the `terminal-browser` skill for the same routine work when running
  inside Rex (`REX_BLOCK` is set) with the `terminal-browser` command installed. Use Playwright instead for content inside
  cross-origin iframes, which terminal-browser cannot read or operate.
- Use Playwright only when the task requires Playwright E2E tests,
  Chromium-specific or cross-browser behavior, viewport/device emulation,
  network mocking, tracing/video, or another CDP-only feature. Content inside
  cross-origin iframes also qualifies. If neither cmux-browser nor terminal-browser
  is available, Playwright may be used as the fallback. Inside Rex,
  terminal-browser's own viewport, HAR, and trace commands are fine for debugging.
- Every Playwright invocation (API, wrapper, or CLI) MUST use an isolated
  session/profile. MUST NOT attach to the user's normal Chrome through
  CDP/extension or reuse its profile unless the user explicitly requests it.
  When using `playwright-cli`, use a named isolated session and close it in the
  same task.
- This routing does not replace the host's web-research policy. Follow its
  cross-research-first routing, including the narrow ax HTTP/body exception for
  a simple fetch of a known public official raw-Markdown URL. Use Grok Web Search
  for ordinary Web search/discovery and Firecrawl for official-page/body
  verification, JS, scraping, crawling, and multi-page research.
