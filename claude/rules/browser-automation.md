# Browser Automation Routing

- **GitHub PR screenshot attachments**: Upload requested screenshots with the
  installed `gh` CLI using `gh pr create ... --attach <file>` or
  `gh pr edit <number> --attach <file>`. If CLI attachment is unavailable
  or fails, report the issue. Use browser upload only when the user explicitly
  requests it.
- MUST prefer the `terminal-browser` skill for routine UI inspection, screenshots,
  navigation, form interaction, and data extraction when running inside Rex
  (`REX_BLOCK` is set) with the `terminal-browser` command installed. Use
  Playwright instead for content inside cross-origin iframes, which
  terminal-browser cannot read or operate.
- Delegate localhost UI checks that terminal-browser alone can complete, with
  fixed steps and pass criteria, to a cheaper model through the `terminal-browser` skill's `run_browser.sh`, then review its
  report and screenshots. Keep checks of only a few actions, root-cause
  investigation, logins, non-localhost pages, and irreversible actions in the
  main agent.
- Use Playwright only when the task requires Playwright E2E tests,
  Chromium-specific or cross-browser behavior, viewport/device emulation,
  network mocking, tracing/video, or another CDP-only feature. Content inside
  cross-origin iframes also qualifies. If `terminal-browser` is unavailable,
  Playwright may be used as the fallback. Inside Rex,
  terminal-browser's own viewport, HAR, and trace commands are fine for debugging.
- On macOS, use the `mac-browser` skill to drive real Chrome when the user must
  log in with a passkey or the 1Password extension, when operating cross-origin
  iframes in a visible window, or when several accounts must be logged in at
  once. Get the user's approval before using its dedicated profile.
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
