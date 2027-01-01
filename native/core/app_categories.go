package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"sort"
	"strings"
)

type Category struct {
	ID                 string `json:"id"`
	Name               string `json:"name"`
	Group              string `json:"group,omitempty"`
	Parent             string `json:"parent,omitempty"`
	NumberedPagination bool   `json:"numberedPagination,omitempty"`
}

type categoryFields Category

type categoryJSON struct {
	categoryFields
	Parent             json.RawMessage `json:"parent"`
	NumberedPagination json.RawMessage `json:"numberedPagination"`
}

func (row categoryJSON) category() Category {
	item := Category(row.categoryFields)
	_ = json.Unmarshal(row.Parent, &item.Parent)
	_ = json.Unmarshal(row.NumberedPagination, &item.NumberedPagination)
	return item
}

func (item *Category) UnmarshalJSON(data []byte) error {
	var row categoryJSON
	if err := json.Unmarshal(data, &row); err != nil {
		return err
	}
	*item = row.category()
	return nil
}

func nativeCatalogKey(source, category string) string {
	source = canonicalProviderSource(source)
	if category = strings.TrimSpace(category); category != "" {
		return source + "|" + category
	}
	return source
}

// nativeExtendSignature 把二级筛选值拼成稳定的缓存键片段（键排序，避免顺序不同算两次）。
func nativeExtendSignature(extend map[string]string) string {
	if len(extend) == 0 {
		return ""
	}
	keys := make([]string, 0, len(extend))
	for key, value := range extend {
		if strings.TrimSpace(value) == "" {
			continue
		}
		keys = append(keys, key)
	}
	if len(keys) == 0 {
		return ""
	}
	sort.Strings(keys)
	var b strings.Builder
	for _, key := range keys {
		b.WriteString("&")
		b.WriteString(key)
		b.WriteString("=")
		b.WriteString(extend[key])
	}
	return b.String()
}

func ValidNativeCategory(source, category string) bool {
	if category == "" {
		return true
	}
	if len(category) > 128 || strings.ContainsAny(category, "|\x00\r\n") {
		return false
	}
	if descriptor, ok := registeredDescriptor(source); ok {
		return descriptor.ValidCategory != nil && descriptor.ValidCategory(category)
	}
	return false

}

// nativeFilters 返回某站源每个分类的二级筛选项（TVBox filters）。
// 不支持的站源返回空表，前端自然不显示筛选条。
func (engine *nativeEngine) nativeFilters(ctx context.Context, source string) (map[string][]CategoryFilter, error) {
	source = canonicalProviderSource(source)
	empty := map[string][]CategoryFilter{}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return empty, errors.New("请选择有效站源")
	}
	filtered, ok := providerAs[FilterCataloger](p)
	if !ok {
		return empty, nil
	}
	filters, err := filtered.CategoryFilters(ctx)
	if err != nil {
		return empty, err
	}
	if filters == nil {
		return empty, nil
	}
	return filters, nil
}

func ValidNativeSearchCategory(source, category string) bool {
	if category == "" {
		return true
	}
	if len(category) > 128 || strings.ContainsAny(category, "|/\\\x00\r\n") {
		return false
	}
	if descriptor, ok := registeredDescriptor(source); ok {
		for _, item := range descriptor.SearchCategories {
			if item.ID == category {
				return true
			}
		}
	}
	return false
}

func (engine *nativeEngine) nativeCategories(ctx context.Context, source string, force bool) ([]Category, error) {
	source = canonicalProviderSource(source)
	all := []Category{{Name: "全部"}}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	revision, fallbackRevisions := categoryCacheRevision(p)
	engine.mu.Lock()
	cached := append([]Category{}, engine.categoryOptions[source]...)
	cachedRevision := engine.categoryVersions[source]
	engine.mu.Unlock()
	if len(cached) > 1 && cachedRevision == revision && !force {
		return cached, nil
	}
	categories, err := p.Categories(ctx, force)
	incomplete := errors.Is(err, ErrCategoriesIncomplete)
	if !force && len(cached) > 1 && ctx.Err() == nil &&
		(len(categories) == 0 || (err != nil && !incomplete)) && slices.Contains(fallbackRevisions, cachedRevision) {
		return cached, nil
	}
	all = append(all, categories...)
	if incomplete {
		return all, nil
	}
	if err != nil {
		return nil, err
	}
	if len(all) == 1 {
		return nil, errors.New("站源暂未返回内容分类，请稍后重试")
	}
	engine.rememberCategories(source, revision, all)
	return all, nil
}

func (engine *nativeEngine) rememberCategories(source, revision string, all []Category) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if engine.categoryOptions == nil {
		engine.categoryOptions = map[string][]Category{}
	}
	if engine.categoryVersions == nil {
		engine.categoryVersions = map[string]string{}
	}
	engine.categoryOptions[source] = all
	engine.categoryVersions[source] = revision
	engine.writeCatalogDiskLocked()
}

func categoryCacheRevision(p Provider) (revision string, fallbackRevisions []string) {
	if provider, ok := p.(*jsProvider); ok {
		digest := fmt.Sprintf("%x", provider.module.revision)
		version := provider.module.manifest.Version
		if provider.bundledNumberedCategories() {
			return "3:" + digest, []string{version}
		}
		return "4:" + digest, []string{"2:" + digest, version}
	}
	return "2:", []string{""}
}
