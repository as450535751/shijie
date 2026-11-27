package core

import (
	"strings"
	"testing"
)

func TestExpandIndexAddresses(t *testing.T) {
	cases := []struct {
		name   string
		input  string
		want   string
		prefix bool
	}{
		{
			name:   "github 网页地址",
			input:  "https://github.com/1021419217/xg-modules",
			want:   "https://raw.githubusercontent.com/1021419217/xg-modules/main/index.json",
			prefix: true,
		},
		{
			name:   "裸 owner/repo",
			input:  "1021419217/xg-modules",
			want:   "https://raw.githubusercontent.com/1021419217/xg-modules/main/index.json",
			prefix: true,
		},
		{
			name:   "带 .git 后缀",
			input:  "https://github.com/1021419217/xg-modules.git",
			want:   "https://raw.githubusercontent.com/1021419217/xg-modules/main/index.json",
			prefix: true,
		},
		{
			name:   "明确 json 地址原样返回",
			input:  "https://gh-proxy.com/https://raw.githubusercontent.com/a/b/main/index.json",
			want:   "https://gh-proxy.com/https://raw.githubusercontent.com/a/b/main/index.json",
			prefix: false,
		},
	}

	for _, c := range cases {
		got := expandIndexAddresses(c.input)
		if len(got) == 0 {
			t.Errorf("%s: 没有返回任何地址", c.name)
			continue
		}
		if c.prefix {
			if got[0] != c.want {
				t.Errorf("%s: 首条 = %q，期望 %q", c.name, got[0], c.want)
			}
			// 应包含代理镜像
			joined := strings.Join(got, "\n")
			if !strings.Contains(joined, "gh-proxy.com") {
				t.Errorf("%s: 缺少代理镜像", c.name)
			}
			// 应同时覆盖 main 与 master
			if !strings.Contains(joined, "/master/index.json") {
				t.Errorf("%s: 缺少 master 分支候选", c.name)
			}
		} else if len(got) != 1 || got[0] != c.want {
			t.Errorf("%s: got %v，期望单条 %q", c.name, got, c.want)
		}
	}
}
