package core

type nativeSourceInfo struct {
	ID               string              `json:"id"`
	Name             string              `json:"name"`
	Description      string              `json:"description"`
	Group            string              `json:"group"`
	GroupName        string              `json:"groupName"`
	EntryName        string              `json:"entryName"`
	Hosts            []string            `json:"hosts,omitempty"`
	BaseURL          string              `json:"baseUrl,omitempty"`
	CustomAction     *CustomActionButton `json:"customAction,omitempty"`
	Available        bool                `json:"available"`
	Search           bool                `json:"search"`
	SearchCategories []Category          `json:"searchCategories,omitempty"`
	Suggestions      bool                `json:"suggestions"`
	Recommendations  bool                `json:"recommendations"`
	Danmaku          bool                `json:"danmaku"`
	Comments         bool                `json:"comments"`
	Live             bool                `json:"live"`
	ImageTransform   bool                `json:"imageTransform,omitempty"`
	SiteRotation     bool                `json:"siteRotation,omitempty"`
	Devices          bool                `json:"devices"`
	Account          bool                `json:"account"`
	Metadata         bool                `json:"metadata"`
	Seasons          bool                `json:"seasons"`
	Adult            bool                `json:"adult"`
	VIPPrompt        bool                `json:"vipPrompt"`
}

func (engine *nativeEngine) sourceList() []nativeSourceInfo {
	registered := registeredDescriptors()
	list := make([]nativeSourceInfo, 0, len(registered))
	for _, descriptor := range registered {
		id := descriptor.ID
		p, ok := engine.downloader.provider(id)
		if !ok {
			continue
		}
		info := nativeSourceInfo{
			ID: id, Name: descriptor.Name, Description: descriptor.Description,
			Group: descriptor.Group, GroupName: descriptor.GroupName, EntryName: descriptor.EntryName,
			Hosts: append([]string(nil), descriptor.Hosts...), BaseURL: descriptor.BaseURL,
			Available: nativeSourceAvailable(id), VIPPrompt: !descriptor.SkipVIPPrompt, Adult: descriptor.Adult,
		}
		_, search := providerAs[Searcher](p)
		_, warningSearch := providerAs[WarningSearcher](p)
		_, categorySearch := providerAs[CategorySearcher](p)
		info.Search = search || warningSearch || categorySearch
		if info.Search && len(descriptor.SearchCategories) > 0 {
			info.SearchCategories = append([]Category(nil), descriptor.SearchCategories...)
		}
		_, info.Suggestions = providerAs[Suggester](p)
		_, info.Recommendations = providerAs[Recommender](p)
		_, info.Danmaku = providerAs[DanmakuProvider](p)
		_, info.Comments = providerAs[CommentProvider](p)
		_, info.Live = providerAs[LiveProvider](p)
		_, info.ImageTransform = providerAs[imageTransformProvider](p)
		_, info.Devices = providerAs[DeviceProvider](p)
		_, info.Account = providerAs[AccountProvider](p)
		_, info.Metadata = providerAs[MetadataEnricher](p)
		// 模块声明了 customAction 才有这个入口。
		// 这里不走 providerAs：能力表只由 manifest.capabilities 填充，
		// customAction 是独立字段，不参与能力声明。
		if module, ok := p.(*jsProvider); ok {
			info.CustomAction = module.customActionButton()
			info.SiteRotation = module.module.manifest.HostRotation
		}
		_, info.Seasons = providerAs[SeasonProvider](p)
		list = append(list, info)
	}
	return list
}
