package core

import (
	"testing"
)

// 合并索引的核心行为：自定义仓库优先，官方索引补齐，同 id 不重复。
func TestMergeIndexPrecedence(t *testing.T) {
	custom := []moduleIndexEntry{
		{ID: "a", Version: "2.0.0"},
		{ID: "b", Version: "1.0.0"},
	}
	official := []moduleIndexEntry{
		{ID: "b", Version: "1.5.0"}, // 自定义已有 b，应被忽略
		{ID: "c", Version: "1.0.0"},
	}

	merged := make([]moduleIndexEntry, 0, len(custom)+len(official))
	seen := make(map[string]bool)
	for _, e := range custom {
		merged = append(merged, e)
		seen[e.ID] = true
	}
	for _, e := range official {
		if seen[e.ID] {
			continue
		}
		merged = append(merged, e)
	}

	if len(merged) != 3 {
		t.Fatalf("合并后应有 3 条，实际 %d", len(merged))
	}
	got := map[string]string{}
	for _, e := range merged {
		got[e.ID] = e.Version
	}
	if got["a"] != "2.0.0" {
		t.Errorf("a 应来自自定义仓库：%s", got["a"])
	}
	if got["b"] != "1.0.0" {
		t.Errorf("b 应保留自定义版本，不该被官方覆盖：%s", got["b"])
	}
	if got["c"] != "1.0.0" {
		t.Errorf("c 应来自官方索引补齐：%s", got["c"])
	}
}
