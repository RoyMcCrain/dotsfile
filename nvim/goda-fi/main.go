// goda-fi の設定。ファイル検索の候補、絞り込み、一覧の見た目を決める。
package main

import (
	"github.com/Shougo/goda-fi-ext/ext/filter/matchersubstring"
	kindfile "github.com/Shougo/goda-fi-ext/ext/kind/file"
	kindword "github.com/Shougo/goda-fi-ext/ext/kind/word"
	"github.com/Shougo/goda-fi-ext/ext/source/buffer"
	"github.com/Shougo/goda-fi-ext/ext/source/fileold"
	"github.com/Shougo/goda-fi-ext/ext/source/filerec"
	"github.com/Shougo/goda-fi-ext/ext/source/register"
	"github.com/Shougo/goda-fi-ext/ext/source/rg"
	"github.com/Shougo/goda-fi-ui-ff.vim/ui/ff"
	"github.com/Shougo/goda-fi.vim/fi"
)

func main() {
	b := fi.New()

	b.AddUI(ff.New(ff.Params{
		Split:                 "floating",
		WinWidth:              "&columns * 9 / 10",
		AutoResize:            true,
		DisplaySourceName:     "short",
		FloatingBorder:        "rounded",
		FloatingTitle:         "Find sources, <v>, <s>, <i>, <p> or <ESC>",
		PreviewFloating:       true,
		PreviewFloatingBorder: "rounded",
	}))

	b.AddSource(filerec.New(filerec.Params{
		IgnoredDirectories: []string{".git", "node_modules", "vendor", ".next"},
	}))
	b.AddSource(buffer.New())
	b.AddSource(register.New(register.Params{}))
	b.AddSource(fileold.New())
	b.AddSource(rg.New(rg.Params{Args: []string{"--json"}}))
	b.AddSource(gitdiffSource{})

	b.AddFilter(matchersubstring.New(matchersubstring.Params{
		HighlightMatched: "Title",
	}))

	b.AddKind(kindfile.New(kindfile.Params{}))
	b.AddKind(kindword.New())

	b.PatchGlobal(fi.Options{
		UI:      "ff",
		Sources: fi.Sources("filerec", "buffer", "register", "fileold"),
		SourceOptions: map[string]fi.SourceOptions{
			"_": {Matchers: []string{"matchersubstring"}},
		},
		KindOptions: map[string]fi.KindOptions{
			"file": {DefaultAction: "open"},
			"word": {DefaultAction: "append"},
		},
		UIOptions: map[string]fi.UIOptions{
			"ff": {FilterPrompt: new("> ")},
		},
	})

	b.Main()
}
