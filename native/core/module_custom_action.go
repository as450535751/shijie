package core

import (
	"context"
	"encoding/json"
	"errors"
	"time"
)

// 定制功能：模块 manifest 里写 customAction 后，长按站源会多一个入口。
//
// 契约与 Legado 的登录界面 v2 同构，便于把已有书源的 loginUi/loginAction 直接搬过来：
//
//	ui(state)            -> {"rows":[{...}]}
//	action(name, state, form) -> {"state":{...}} | {"error":{...}} | {"close":true}
//
// 宿主只当渲染器，界面结构、可用动作、校验全在模块里决定。
const customActionTimeout = 30 * time.Second

// CustomActionRenderer 由实现了定制功能的 provider 提供。
type CustomActionRenderer interface {
	CustomActionUI(ctx context.Context, state json.RawMessage) (json.RawMessage, error)
	CustomAction(ctx context.Context, action string, state, form json.RawMessage) (json.RawMessage, error)
}

// CustomActionButton 是给前端的长按菜单项描述。
type CustomActionButton struct {
	Label       string `json:"label"`
	Description string `json:"description,omitempty"`
}

func (module *jsModule) customActionButton() *CustomActionButton {
	decl := module.manifest.CustomAction
	if decl == nil {
		return nil
	}
	label := decl.Label
	if label == "" {
		label = "定制功能"
	}
	return &CustomActionButton{Label: label, Description: decl.Description}
}

func (p *jsProvider) customActionButton() *CustomActionButton {
	return p.module.customActionButton()
}

func (p *jsProvider) CustomActionUI(ctx context.Context, state json.RawMessage) (json.RawMessage, error) {
	if p.module.manifest.CustomAction == nil {
		return nil, errors.New("该站源没有定制功能")
	}
	callCtx, cancel := context.WithTimeout(ctx, customActionTimeout)
	defer cancel()
	var result json.RawMessage
	if err := p.call(callCtx, "customActionUi", &result, moduleRaw(state)); err != nil {
		return nil, err
	}
	return result, nil
}

func (p *jsProvider) CustomAction(
	ctx context.Context,
	action string,
	state, form json.RawMessage,
) (json.RawMessage, error) {
	if p.module.manifest.CustomAction == nil {
		return nil, errors.New("该站源没有定制功能")
	}
	callCtx, cancel := context.WithTimeout(ctx, customActionTimeout)
	defer cancel()
	var result json.RawMessage
	if err := p.call(callCtx, "customAction", &result, action, moduleRaw(state), moduleRaw(form)); err != nil {
		return nil, err
	}
	return result, nil
}

// customAction 处理前端发来的定制功能请求。
// command 为空时返回初始 UI；否则 command 是要触发的动作名。
func (engine *nativeEngine) customAction(ctx context.Context, input nativeInput) (any, error) {
	source := nativeActionSource(input)
	if source == "" {
		return nil, errors.New("站源无效")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("站源未安装或已停用")
	}
	if siteGrantCommands[input.Command] {
		js, _ := p.(*jsProvider)
		return engine.moduleSiteCommand(ctx, js, input.Command, input.URL)
	}
	// 同 app_source_list：customAction 不进能力表，直接按接口断言。
	renderer, ok := p.(CustomActionRenderer)
	if !ok {
		return nil, errors.New("该站源没有定制功能")
	}
	state := json.RawMessage(input.Message)
	form := json.RawMessage(input.Command)
	if len(state) == 0 {
		state = nil
	}
	if len(form) == 0 {
		form = nil
	}
	if input.URL == "" {
		ui, err := renderer.CustomActionUI(ctx, state)
		if err != nil {
			return nil, err
		}
		return map[string]any{"ui": json.RawMessage(ui)}, nil
	}
	result, err := renderer.CustomAction(ctx, input.URL, state, form)
	if err != nil {
		return nil, err
	}
	return map[string]any{"result": json.RawMessage(result)}, nil
}
