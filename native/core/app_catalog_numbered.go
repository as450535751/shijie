package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"
)

const nativeNumberedCatalogLimit = 96

var errNativeNumberedCatalog = errors.New("此分类不支持跳页")

type CatalogPagination struct {
	Page       int `json:"page"`
	TotalPages int `json:"totalPages,omitempty"`
}

type nativeNumberedCatalogKey struct {
	Provider Provider
	Category string
	Page     int
	Extend   string
}

type nativeNumberedCatalogEntry struct {
	Result    nativeCatalogResult
	UpdatedAt time.Time
}

func normalizeCatalogItems(items []Drama) []LibraryDrama {
	result := make([]LibraryDrama, 0, len(items))
	seen := make(map[string]bool, len(items))
	for _, drama := range items {
		if drama.ID == "" || seen[drama.ID] {
			continue
		}
		seen[drama.ID] = true
		result = append(result, NativeNormalize(drama))
	}
	return result
}

func (p *jsProvider) bundledNumberedCategories() bool {
	return p.module.manifest.ID == "guangsuzy" &&
		fmt.Sprintf("%x", p.module.revision) == "baf435375205e0965119e404c7738b5bdc7b19d05bbf9e7321c26d19fa1fd479" &&
		isBundledModule(p.module.manifest.ID)
}

func (p *jsProvider) applyBundledNumberedCategories(categories []Category) {
	if !p.bundledNumberedCategories() {
		return
	}
	parents := make(map[string]bool, len(categories))
	for _, item := range categories {
		parents[item.Parent] = true
	}
	for i, item := range categories {
		categories[i].NumberedPagination = item.ID != "" && !parents[item.ID]
	}
}

func (engine *nativeEngine) moduleNumberedCategory(ctx context.Context, source, category string, provider *jsProvider, load bool) (bool, error) {
	if provider.Descriptor().ContinuousFeed {
		return false, nil
	}
	revision, _ := categoryCacheRevision(provider)
	engine.mu.Lock()
	cached := engine.categoryOptions[source]
	declared := engine.categoryVersions[source] == revision && slices.ContainsFunc(cached, func(item Category) bool {
		return item.ID == category && item.NumberedPagination
	})
	complete := len(cached) > 0 && engine.categoryVersions[source] == revision
	engine.mu.Unlock()
	if complete || !load {
		return declared, nil
	}
	categories, err := provider.Categories(ctx, false)
	if err != nil && !errors.Is(err, ErrCategoriesIncomplete) {
		return false, err
	}
	return slices.ContainsFunc(categories, func(item Category) bool {
		return item.ID == category && item.NumberedPagination
	}), nil
}

func (engine *nativeEngine) readCatalogPage(ctx context.Context, source, category string, page int, registered Provider) ([]Drama, bool, *CatalogPagination, error) {
	switch provider := registered.(type) {
	case *jsProvider:
		items, more, pagination, err := provider.catalogPageWithPagination(ctx, page, category)
		if err != nil {
			return items, more, nil, err
		}
		if declared, _ := engine.moduleNumberedCategory(ctx, source, category, provider, false); !declared {
			return items, more, nil, nil
		}
		if pagination == nil {
			pagination = &CatalogPagination{Page: page}
		}
		if pagination.Page != page {
			pagination = nil
		} else if pagination.TotalPages < page {
			pagination.TotalPages = 0
		}
		return items, more, pagination, nil
	case *tvboxProvider:
		return provider.catalogPageWithPagination(ctx, page, category, nil)
	default:
		items, more, err := registered.CatalogPage(ctx, page, category)
		return items, more, nil, err
	}
}

func (engine *nativeEngine) nativeNumberedCatalog(ctx context.Context, input nativeInput) (nativeCatalogResult, error) {
	var result nativeCatalogResult
	if input.Page < 1 {
		return result, errors.New("请输入有效页码")
	}
	source := canonicalProviderSource(input.Source)
	category := strings.TrimSpace(input.Category)
	provider, ok := engine.downloader.provider(source)
	if !ok || !ValidNativeCategory(source, category) {
		return result, errors.New("内容分类无效")
	}
	unlock, err := engine.lockSourceCatalog(ctx, source)
	if err != nil {
		return result, err
	}
	defer unlock()
	if err = ctx.Err(); err != nil {
		return result, err
	}

	switch p := provider.(type) {
	case *jsProvider:
		declared, err := engine.moduleNumberedCategory(ctx, source, category, p, true)
		if err != nil {
			return result, err
		}
		if !declared || len(input.Extend) > 0 {
			return result, errNativeNumberedCatalog
		}
	case *tvboxProvider:
		engine.mu.Lock()
		known := engine.catalogStates[nativeCatalogKey(source, category)].Pagination
		engine.mu.Unlock()
		if category == "" || category == "all" || known == nil || !p.supportsNumberedFilters(input.Extend) {
			return result, errNativeNumberedCatalog
		}
	default:
		return result, errNativeNumberedCatalog
	}

	filters, _ := json.Marshal(input.Extend)
	if len(input.Extend) == 0 {
		filters = nil
	}
	key := nativeNumberedCatalogKey{provider, category, input.Page, string(filters)}
	engine.mu.Lock()
	cached, found := engine.numberedCatalogs[key]
	engine.mu.Unlock()
	if found && !input.Force && time.Since(cached.UpdatedAt) < nativeCatalogTTL {
		return cached.Result, nil
	}

	var items []Drama
	switch p := provider.(type) {
	case *jsProvider:
		items, result.HasMore, result.Pagination, err = p.catalogPageWithPagination(ctx, input.Page, category)
		if err == nil && result.Pagination == nil {
			result.Pagination = &CatalogPagination{Page: input.Page}
		}
	case *tvboxProvider:
		items, result.HasMore, result.Pagination, err = p.catalogPageWithPagination(ctx, input.Page, category, input.Extend)
	}
	if err != nil {
		return result, err
	}
	if err = ctx.Err(); err != nil {
		return result, err
	}
	if result.Pagination == nil || result.Pagination.Page != input.Page ||
		(result.Pagination.TotalPages > 0 && result.Pagination.TotalPages < input.Page) {
		return result, errors.New("站源未返回所请求的页码")
	}
	result.Pagination.TotalPages = max(0, result.Pagination.TotalPages)
	if result.Pagination.TotalPages > 0 {
		result.HasMore = input.Page < result.Pagination.TotalPages
	}
	result.Items = normalizeCatalogItems(items)
	result.Page = input.Page
	result.Fresh = true
	engine.cacheNumberedCatalog(key, result)
	return result, nil
}

func (engine *nativeEngine) cacheNumberedCatalog(key nativeNumberedCatalogKey, result nativeCatalogResult) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	now := time.Now()
	if engine.numberedCatalogs == nil {
		engine.numberedCatalogs = make(map[nativeNumberedCatalogKey]nativeNumberedCatalogEntry)
	}
	if _, found := engine.numberedCatalogs[key]; !found && len(engine.numberedCatalogs) >= nativeNumberedCatalogLimit {
		oldestKey, oldestAt := key, now
		for candidate, cached := range engine.numberedCatalogs {
			if !cached.UpdatedAt.After(oldestAt) {
				oldestKey, oldestAt = candidate, cached.UpdatedAt
			}
		}
		delete(engine.numberedCatalogs, oldestKey)
	}
	engine.numberedCatalogs[key] = nativeNumberedCatalogEntry{result, now}
}
