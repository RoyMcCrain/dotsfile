// goda-pm の設定。プラグインの取得方法と、読み込む TOML を決める。
package main

import (
	"context"
	"maps"
	"strings"

	"github.com/Shougo/goda-pm-ext-lazy.vim/ext/lazy"
	"github.com/Shougo/goda-pm-ext/ext/installer"
	"github.com/Shougo/goda-pm-ext/ext/protocol/git"
	"github.com/Shougo/goda-pm-ext/ext/toml"
	"github.com/Shougo/goda-pm.vim/pm"
)

func main() {
	b := pm.New()
	b.AddProtocol(git.New(git.Params{}))
	b.AddExt(installer.New(installer.Params{
		// サードパーティのプラグインは公開から1日以内のコミットを取り込まない
		MinCommitDays: 1,
	}))
	b.SetConfig(config)
	b.Main()
}

func config(ctx context.Context, c *pm.ConfigArgs) (*pm.ConfigReturn, error) {
	// $GODA_PM_CONFIG_DIR は plugin-manager.lua が Neovim の設定ディレクトリに設定する
	files := []struct {
		path string
		lazy bool
	}{
		{"$GODA_PM_CONFIG_DIR/toml/plugin.toml", false},
		{"$GODA_PM_CONFIG_DIR/toml/plugin_lazy.toml", true},
	}

	var plugins []pm.Plugin
	ftplugins := map[string]string{}
	var hooksFiles []string
	var multipleHooks []pm.MultipleHook
	for _, f := range files {
		t, err := toml.Load(ctx, c.Host, f.path, pm.Plugin{"lazy": f.lazy})
		if err != nil {
			return nil, err
		}
		for _, p := range t.Plugins {
			plugins = append(plugins, ownDefaults(p))
		}
		pm.MergeFtplugins(ftplugins, t.Ftplugins)
		multipleHooks = append(multipleHooks, t.MultipleHooks...)
		if t.HooksFile != "" {
			hooksFiles = append(hooksFiles, t.HooksFile)
		}
	}

	r, err := lazy.MakeState(ctx, c.Host, plugins)
	if err != nil {
		return nil, err
	}
	return &pm.ConfigReturn{
		Ftplugins:     ftplugins,
		HooksFiles:    hooksFiles,
		MultipleHooks: multipleHooks,
		Plugins:       r.Plugins,
		StateLines:    r.StateLines,
	}, nil
}

// ownDefaults は Shougo のプラグインだけ、インストーラーの待機日数を 0 にする。
// 待機日数の 1 日は、サードパーティのプラグインにだけ効かせる。
func ownDefaults(p pm.Plugin) pm.Plugin {
	if !strings.HasPrefix(p.String("repo"), "Shougo/") {
		return p
	}
	attrs, _ := p["extAttrs"].(map[string]any)
	if _, ok := attrs["installerMinCommitDays"]; ok {
		return p
	}
	attrs = maps.Clone(attrs)
	if attrs == nil {
		attrs = map[string]any{}
	}
	attrs["installerMinCommitDays"] = 0
	p = p.Clone()
	p["extAttrs"] = attrs
	return p
}
