-- Rex config. Docs: https://www.superlogical.com/rex/docs/llms.txt

-- terminal-browser は起動に使った絶対パスを報告する。Rex は名前だけの規則では信頼しないため、パスまで書く。
rex.set("resume.trust.terminal-browser", {
  command = {
    os.getenv("HOME") .. "/.local/share/devbox/global/default/.devbox/nix/profile/default/bin/terminal-browser",
    "open",
    rex.match.name { prefix = "--restore=" },
  },
})
