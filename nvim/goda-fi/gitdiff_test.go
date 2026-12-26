package main

import (
	"reflect"
	"testing"
)

func TestParseAndMergeChanges(t *testing.T) {
	tests := []struct {
		name     string
		unstaged string
		staged   string
		want     []change
	}{
		{
			name:     "modified",
			unstaged: "M\x00a.go\x00",
			want:     []change{{path: "a.go", status: 'M'}},
		},
		{
			name:     "staged and unstaged of one file are staged",
			unstaged: "M\x00a.go\x00",
			staged:   "M\x00a.go\x00",
			want:     []change{{path: "a.go", status: 'M', staged: true}},
		},
		{
			name:     "rename shows the new path",
			unstaged: "R100\x00old.go\x00new.go\x00",
			want:     []change{{path: "new.go", status: 'R'}},
		},
		{
			name:     "conflict is neither modified nor staged",
			unstaged: "U\x00a.go\x00M\x00a.go\x00",
			staged:   "U\x00a.go\x00",
			want:     []change{{path: "a.go", status: 'U'}},
		},
		{
			name:     "staged first, then by path",
			unstaged: "M\x00b.go\x00M\x00a.go\x00",
			staged:   "M\x00z.go\x00",
			want: []change{
				{path: "z.go", status: 'M', staged: true},
				{path: "a.go", status: 'M'},
				{path: "b.go", status: 'M'},
			},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			// Arrange
			unstaged, err := parseNameStatus(tt.unstaged, false)
			if err != nil {
				t.Fatal(err)
			}
			staged, err := parseNameStatus(tt.staged, true)
			if err != nil {
				t.Fatal(err)
			}

			// Act
			got := mergeChanges(unstaged, staged)

			// Assert
			if !reflect.DeepEqual(got, tt.want) {
				t.Errorf("mergeChanges() = %+v, want %+v", got, tt.want)
			}
		})
	}
}
