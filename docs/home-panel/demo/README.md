# 晴屿 · 首页

手机端设计示意，未做实机验证。片名、站源、分类和更新状态均为演示样例。可对照[首页方案](../README.md)与[离线交互原型](../preview.html)查看。

## 首页与卡片编辑

在首页点「添加」新建卡片，或者从栏目右侧的「⋯」编辑已有卡片。示例里，「周末片单」只看光影馆的「电影 / 剧情」，使用竖图网格、留白和横向翻页。修改后先看卡片预览，再点「保存」。

[![左侧为晴屿首页，右侧为选择指定分类的卡片编辑页](home-editor.png)](home-editor.png)

## 滑动演示

蓝点表示手指位置。动图循环演示两次手势；实际浏览由用户滑动触发。

1. **在海报上左滑**：「周末片单」切到第二组，页码跟着变。下方「山野放映室」原地不动。横向最多三组。
2. **在宽图上上滑**：两组宽图跟随整个首页上移，直接看到「重温经典」和「城市漫游」。页头和底栏固定。纵向最多两组，常规卡片连同标题、控件、内边距占可用高度的 85% 以内。这里是 324 / 704，约 46%。

要继续浏览某个站源或分类，点栏目右侧的「全部」。首页不会在卡片内继续加载。

[![左滑切换海报，再上滑越过两组宽图进入下一张卡片](swipe.gif)](swipe.gif)

[查看三步静态分解图](swipe-steps.png)

## 管理卡片与整站展示

从首页点「管理」可以添加、排序、隐藏、编辑或删除卡片。右图的「山野放映室」选中「整个模块」，展示自然志的整站内容，搭配宽图网格、柔底和纵向连排。

[![卡片管理和选择整个模块的编辑页](manage-editor.png)](manage-editor.png)

## 六种布局

布局、外观和滑动方向可分别选择。下图保留早期设计。最新主次拼贴为左一右四，瀑布流按封面比例优先补短列，见[布局说明](../README.md#6-种内容布局)和[交互原型](../preview.html)。

[![竖图网格、宽图网格、瀑布流、焦点大图、主次拼贴和紧凑片单](layouts.png)](layouts.png)

## 照片来源

以下链接对应 [Unsplash](https://unsplash.com/) 的公开照片（[使用许可](https://unsplash.com/license)）。按示例片名列出，照片经过裁切、调色和文字排版。图片已合成到设计稿，查看本地成品无需联网。

| 使用位置 | 原照片 |
| --- | --- |
| 竖图网格 · 第一组 | [晚风来信](https://images.unsplash.com/photo-1500530855697-b586d89ba3ee?w=1120&fit=max&fm=jpg&q=86) · [夏日航线](https://images.unsplash.com/photo-1533105079780-92b9be482077?w=1120&fit=max&fm=jpg&q=86) · [远山之后](https://images.unsplash.com/photo-1519681393784-d120267933ba?w=1120&fit=max&fm=jpg&q=86) |
| 竖图网格 · 第二组 | [落日公园](https://images.unsplash.com/photo-1470252649378-9c29740c9fa8?w=1120&fit=max&fm=jpg&q=86) · [喧哗以北](https://images.unsplash.com/photo-1503899036084-c55cdd92da26?w=1120&fit=max&fm=jpg&q=86) · [在海边见](https://images.unsplash.com/photo-1507525428034-b723cf961d3e?w=1120&fit=max&fm=jpg&q=86) |
| 宽图网格 | [雾中漫步](https://images.unsplash.com/photo-1470071459604-3b5ec3a7fe05?w=1120&fit=max&fm=jpg&q=86) · [风过雪线](https://images.unsplash.com/photo-1493246507139-91e8fad9978e?w=1120&fit=max&fm=jpg&q=86) · [湖上的岛](https://images.unsplash.com/photo-1501785888041-af3ef285b470?w=1120&fit=max&fm=jpg&q=86) · [潮落时分](https://images.unsplash.com/photo-1500375592092-40eb2168fd21?w=1120&fit=max&fm=jpg&q=86) |
| 瀑布流 | [暮色车站](https://images.unsplash.com/photo-1519501025264-65ba15a82390?w=1120&fit=max&fm=jpg&q=86) · [黄昏的桥](https://images.unsplash.com/photo-1499856871958-5b9627545d1a?w=1120&fit=max&fm=jpg&q=86) · [青石小巷](https://images.unsplash.com/photo-1480796927426-f609979314bd?w=1120&fit=max&fm=jpg&q=86) · [四月来客](https://images.unsplash.com/photo-1526481280693-3bfa7568e0f3?w=1120&fit=max&fm=jpg&q=86) |
| 焦点大图 | [日落之前](https://images.unsplash.com/photo-1502602898657-3e91760cbb34?w=1120&fit=max&fm=jpg&q=86) |
| 主次拼贴 | [星轨以外](https://images.unsplash.com/photo-1462331940025-496dfbfc7564?w=1120&fit=max&fm=jpg&q=86) · [长夏极光](https://images.unsplash.com/photo-1531366936337-7c912a4589a7?w=1120&fit=max&fm=jpg&q=86) · [森林一夜](https://images.unsplash.com/photo-1519608487953-e999c86e7455?w=1120&fit=max&fm=jpg&q=86) |
| 紧凑片单 | [山间来客](https://images.unsplash.com/photo-1472396961693-142e6e269027?w=1120&fit=max&fm=jpg&q=86) · [万物生长](https://images.unsplash.com/photo-1441974231531-c6227db76b6e?w=1120&fit=max&fm=jpg&q=86) · [清晨六点](https://images.unsplash.com/photo-1469474968028-56623f02e42e?w=1120&fit=max&fm=jpg&q=86) |
