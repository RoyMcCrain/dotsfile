// goda-cmp の設定。挿入モードとコマンドラインの補完候補を決める。
package main

import (
	"github.com/Shougo/goda-cmp-ext/ext/filter/converterremoveoverlap"
	"github.com/Shougo/goda-cmp-ext/ext/filter/matcherhead"
	"github.com/Shougo/goda-cmp-ext/ext/filter/sorterrank"
	"github.com/Shougo/goda-cmp-ext/ext/source/around"
	"github.com/Shougo/goda-cmp-ext/ext/source/buffer"
	"github.com/Shougo/goda-cmp-ext/ext/source/cmdline"
	"github.com/Shougo/goda-cmp-ext/ext/source/cmdlinehistory"
	"github.com/Shougo/goda-cmp-ui-pum.vim/ext/ui/pum"
	"github.com/Shougo/goda-cmp.vim/cmp"
)

func main() {
	b := cmp.New()

	b.AddUI(pum.New())

	b.AddSource(buffer.New(buffer.Params{
		RequireSameFiletype: new(false),
		LimitBytes:          5000000,
		FromAltBuf:          true,
		ForceCollect:        true,
	}))
	b.AddSource(cmdline.New())
	b.AddSource(cmdlinehistory.New(cmdlinehistory.Params{}))
	b.AddSource(around.New(around.Params{}))

	b.AddFilter(matcherhead.New(matcherhead.Params{}))
	b.AddFilter(sorterrank.New())
	b.AddFilter(converterremoveoverlap.New())

	b.PatchGlobal(cmp.Config{
		UI:                 "pum",
		Sources:            []string{"buffer"},
		AutoCompleteEvents: []string{"InsertEnter", "TextChangedI", "TextChangedP", "CmdlineChanged"},
		CmdlineSources: map[string][]string{
			":": {"cmdline", "cmdlinehistory", "around"},
		},
		SourceOptions: map[string]cmp.SourceOption{
			"_": {
				Matchers:   []string{"matcherhead"},
				Sorters:    []string{"sorterrank"},
				Converters: []string{"converterremoveoverlap"},
			},
			"buffer":         {Mark: "B"},
			"cmdline":        {Mark: "CMD"},
			"cmdlinehistory": {Mark: "H"},
			"around":         {Mark: "A"},
		},
	})

	b.Main()
}
