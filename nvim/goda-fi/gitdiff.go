package main

import (
	"context"
	"errors"
	"fmt"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/Shougo/goda-fi-ext/ext/kind/file"
	"github.com/Shougo/goda-fi.vim/fi"
	"github.com/Shougo/goda.vim/sdk"
)

// gitdiffSource は変更されたファイルを一覧する。
// 名前の先頭に、ステージ済みは ● を付け、変更の種類を記号で示す。
type gitdiffSource struct{}

// change は git diff --name-status の1行。
type change struct {
	path   string // リネームとコピーは新しいパス
	status byte   // A, M, D, R, C, U など
	staged bool
}

func (gitdiffSource) Name() string { return "gitdiff" }
func (gitdiffSource) Kind() string { return "file" }

// Gather は作業ツリーとインデックスの差分を、カレントディレクトリのリポジトリから集める。
func (gitdiffSource) Gather(ctx context.Context, _ sdk.Host, a fi.GatherArgs, emit func([]fi.Item) error) error {
	cwd := a.Context.Cwd
	unstaged, err := gitNameStatus(ctx, cwd)
	if err != nil {
		return err
	}
	staged, err := gitNameStatus(ctx, cwd, "--cached")
	if err != nil {
		return err
	}
	top, err := gitTopLevel(ctx, cwd)
	if err != nil {
		return err
	}
	return emit(items(mergeChanges(unstaged, staged), top))
}

// gitNameStatus は差分を -z で読む。パスに空白や記号があっても区切りがずれない。
func gitNameStatus(ctx context.Context, dir string, args ...string) ([]change, error) {
	cmd := exec.CommandContext(ctx, "git", append([]string{"diff", "--name-status", "-z", "--no-relative"}, args...)...)
	cmd.Dir = dir
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("git diff: %w", err)
	}
	return parseNameStatus(string(out), len(args) > 0)
}

// gitTopLevel はリポジトリのルートを返す。git diff のパスはルートからの相対になる。
func gitTopLevel(ctx context.Context, dir string) (string, error) {
	cmd := exec.CommandContext(ctx, "git", "rev-parse", "--show-toplevel")
	cmd.Dir = dir
	out, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("git rev-parse: %w", err)
	}
	return strings.TrimSuffix(string(out), "\n"), nil
}

// parseNameStatus は -z の出力を読む。
// 形式は「M\x00path\x00」、リネームとコピーは「R100\x00old\x00new\x00」。
func parseNameStatus(out string, staged bool) ([]change, error) {
	tokens := strings.Split(out, "\x00")
	var changes []change
	for i := 0; i < len(tokens) && tokens[i] != ""; {
		status := tokens[i][0]
		if status == 'R' || status == 'C' {
			// old の後に new が続くので、new を取る
			if i+2 >= len(tokens) {
				return nil, errors.New("git diff: rename without a path")
			}
			changes = append(changes, change{path: tokens[i+2], status: status, staged: staged})
			i += 3
			continue
		}
		if i+1 >= len(tokens) {
			return nil, errors.New("git diff: status without a path")
		}
		changes = append(changes, change{path: tokens[i+1], status: status, staged: staged})
		i += 2
	}
	return changes, nil
}

// mergeChanges は作業ツリーの変更とステージ済みの変更を1つにまとめる。
// 両方にあるファイルは、作業ツリーの状態でステージ済みとして扱う。
// 並びは、ステージ済みを先にして、パス順にする。
func mergeChanges(unstaged, staged []change) []change {
	byPath := map[string]change{}
	var order []string
	for _, c := range unstaged {
		prev, ok := byPath[c.path]
		if !ok {
			order = append(order, c.path)
		}
		// 競合中のファイルは U と M の2行が出るので、U を残す
		if prev.status == 'U' {
			continue
		}
		byPath[c.path] = c
	}
	for _, c := range staged {
		if prev, ok := byPath[c.path]; ok {
			prev.staged = c.status != 'U'
			byPath[c.path] = prev
			continue
		}
		order = append(order, c.path)
		byPath[c.path] = c
	}

	merged := make([]change, 0, len(order))
	for _, p := range order {
		merged = append(merged, byPath[p])
	}
	slices.SortStableFunc(merged, func(a, b change) int {
		if a.staged != b.staged {
			if a.staged {
				return -1
			}
			return 1
		}
		return strings.Compare(a.path, b.path)
	})
	return merged
}

// items は一覧の項目を作る。表示はルートからの相対パス、動作は絶対パスを使う。
func items(changes []change, top string) []fi.Item {
	out := make([]fi.Item, 0, len(changes))
	for _, c := range changes {
		mark := " "
		if c.staged {
			mark = "●"
		}
		out = append(out, fi.Item{
			Word:   fmt.Sprintf("%s %s %s", mark, statusIcon(c.status), c.path),
			Action: file.ActionData{Path: filepath.Join(top, c.path)},
		})
	}
	return out
}

// statusIcon は変更の種類の記号。
func statusIcon(status byte) string {
	switch status {
	case 'A':
		return "+"
	case 'M':
		return "M"
	case 'D':
		return "-"
	case 'R':
		return "R"
	case 'C':
		return "C"
	case 'T':
		return "T"
	case 'U':
		return "!"
	default:
		return "?"
	}
}
