import argparse
import json
from pathlib import Path
from xml.etree import ElementTree

from PIL import Image, ImageDraw, ImageOps


root = Path(__file__).resolve().parents[1]
windows_sizes = (16, 20, 24, 32, 40, 48, 64, 96, 128, 256)


def path_commands(path):
    points = iter(path.attrib['d'].split())
    for op in points:
        count = {'M': 2, 'C': 6, 'Z': 0}[op]
        yield op, [float(next(points)) for _ in range(count)]


def path_mask(path, size):
    outline = ImageDraw.Outline()
    commands = {'M': outline.move, 'C': outline.curve, 'Z': outline.close}
    for op, values in path_commands(path):
        commands[op](*(v * size / 512 for v in values))
    mask = Image.new('L', (size, size))
    ImageDraw.Draw(mask).shape(outline, fill=255)
    return mask


def flutter_artwork(tile, parts, colors):
    def color(value):
        return f'Color(0xFF{int(value.removeprefix("#"), 16):06X})'

    lines = [
        "part of 'app_logo.dart';",
        '',
        'const _logoExtent = 512.0;',
        f'const _seaColors = [{", ".join(map(color, colors))}];',
        *(f"const _{p.get('id')}Color = {color(p.attrib['fill'])};" for p in parts),
    ]
    commands = {'M': 'moveTo', 'C': 'cubicTo', 'Z': 'close'}
    for path in [tile, *parts]:
        lines.extend(['', f"final _{path.get('id')}Path = Path()"])
        for op, values in path_commands(path):
            args = ', '.join(str(int(v)) if v.is_integer() else str(v) for v in values)
            lines.append(f'  ..{commands[op]}({args})')
        lines[-1] += ';'
    return '\n'.join(lines) + '\n'


def scaled(image, size):
    frame = image.resize((size, size), Image.Resampling.LANCZOS)
    if image.mode == 'RGBA':
        frame.putalpha(image.getchannel('A').resize(frame.size, Image.Resampling.BOX))
    return frame


def load_artwork():
    svg = ElementTree.parse(root / 'lib/assets/brand/brand_icon.svg')
    tile = svg.find(".//*[@id='tile']")
    stops = svg.findall(".//*[@id='sea']/{*}stop")
    parts = svg.findall(".//*[@id='mark']/{*}path")
    if (svg.getroot().get('viewBox') != '0 0 512 512'
            or tile is None
            or [stop.get('offset') for stop in stops] != ['0', '.5', '1']
            or [part.get('id') for part in parts] != ['sail', 'wave']):
        raise ValueError('母版须包含 512 方形画布、三段海色渐变、风帆和浪花。')
    return tile, parts, [stop.attrib['stop-color'] for stop in stops]


def render(tile, parts, colors):
    size = 4096
    gradient = Image.linear_gradient('L').resize((size, size))
    image = ImageOps.colorize(gradient, colors[0], colors[2], colors[1])
    mark = Image.new('RGBA', image.size)
    for part in parts:
        mask = path_mask(part, size)
        image.paste(part.attrib['fill'], mask=mask)
        mark.paste(part.attrib['fill'], mask=mask)
    square = scaled(image, 1024)
    image.putalpha(path_mask(tile, size))
    return scaled(image, 1024), square, scaled(mark, 1024)


def apple_icons(folder, image):
    source = root / folder
    entries = json.loads((source / 'Contents.json').read_text(encoding='utf-8'))['images']
    sizes = {item['filename']: round(float(item['size'].split('x')[0]) * int(item['scale'][:-1]))
             for item in entries if 'filename' in item}
    for extra in source.glob('*.png'):
        if extra.name not in sizes:
            with Image.open(extra) as existing:
                sizes[extra.name] = existing.width
    for name, size in sizes.items():
        yield folder / name, scaled(image, size)


def export(output):
    def save(image, name, **options):
        destination = output / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        image.save(destination, **options)

    outline, parts, colors = load_artwork()
    artwork = output / 'lib/ui/widgets/app_logo.g.dart'
    artwork.parent.mkdir(parents=True, exist_ok=True)
    artwork.write_text(flutter_artwork(outline, parts, colors), encoding='utf-8', newline='\n')
    tile, square, mark = render(outline, parts, colors)
    save(tile, 'lib/assets/brand/brand_icon_master.png')
    frames = [scaled(tile, size) for size in windows_sizes]
    save(tile, 'windows/runner/resources/app_icon.ico',
         sizes=[frame.size for frame in frames], append_images=frames)
    save(scaled(tile, 512), 'linux/runner/resources/app_icon.png')
    mac = Image.new('RGBA', tile.size)
    mac.paste(scaled(tile, 824), (100, 100))
    for platform, image in [('ios', square), ('macos', mac)]:
        for name, icon in apple_icons(Path(platform) / 'Runner/Assets.xcassets/AppIcon.appiconset', image):
            save(icon, name)

    res = Path('android/app/src/main/res')
    background = output / res / 'values/ic_launcher_background.xml'
    background.parent.mkdir(parents=True, exist_ok=True)
    background.write_text(f'''<resources>
    <color name="ic_launcher_top">{colors[0]}</color>
    <color name="ic_launcher_background">{colors[1]}</color>
    <color name="ic_launcher_bottom">{colors[2]}</color>
</resources>
''', encoding='utf-8', newline='\n')
    circle = square.copy()
    mask = Image.new('L', square.size)
    ImageDraw.Draw(mask).ellipse((0, 0, 1023, 1023), fill=255)
    circle.putalpha(mask)
    adaptive = Image.new('RGBA', (1536, 1536))
    adaptive.paste(mark, (256, 256))
    for density, scale in [('mdpi', 1), ('hdpi', 1.5), ('xhdpi', 2), ('xxhdpi', 3), ('xxxhdpi', 4)]:
        folder = res / f'mipmap-{density}'
        save(scaled(tile, round(48 * scale)), folder / 'ic_launcher.png')
        save(scaled(circle, round(48 * scale)), folder / 'ic_launcher_round.png')
        foreground = scaled(adaptive, round(108 * scale))
        save(foreground, folder / 'ic_launcher_foreground.png')
        monochrome = Image.new('RGB', foreground.size, 'white')
        monochrome.putalpha(foreground.getchannel('A'))
        save(monochrome, folder / 'ic_launcher_monochrome.png')
    banner = Image.new('RGB', (640, 360), '#F5F9FC')
    badge = scaled(tile, 220)
    banner.paste(badge, (210, 70), badge)
    save(banner, res / 'drawable-xhdpi/tv_banner.png')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='从帆影 SVG 生成各平台图标与电视横幅；需要 Pillow。')
    parser.add_argument('--output', type=Path, default=root)
    export(parser.parse_args().output)
