package core

import (
	"bytes"
	"context"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"os"
	"path/filepath"
	"strings"
)

const coverThumbnailEdge = 480
const maxThumbnailSourcePixels = 8_000_000

func (cache *nativeCoverCache) thumbnail(ctx context.Context, path string) string {
	original, err := os.Stat(path)
	if err != nil {
		return path
	}
	target := path + ".thumb"
	fresh := func() bool {
		file, err := os.Stat(target)
		return err == nil && file.Size() > 0 && file.ModTime().Equal(original.ModTime())
	}
	if fresh() {
		return target
	}
	select {
	case cache.thumbSlots <- struct{}{}:
		defer func() { <-cache.thumbSlots }()
	case <-ctx.Done():
		return path
	}
	if fresh() {
		return target
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return path
	}
	// Preserve animation and JPEG orientation by using the original in these cases.
	switch {
	case bytes.HasPrefix(data, []byte{0xff, 0xd8}) && !bytes.Contains(data, []byte("Exif\x00\x00")):
	case bytes.HasPrefix(data, []byte("\x89PNG\r\n\x1a\n")) && !bytes.Contains(data, []byte("acTL")):
	default:
		return path
	}
	config, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || config.Width < 1 || config.Height < 1 || config.Width > maxThumbnailSourcePixels/config.Height || max(config.Width, config.Height) <= coverThumbnailEdge {
		return path
	}
	source, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return path
	}
	edge := max(config.Width, config.Height)
	width, height := max(1, config.Width*coverThumbnailEdge/edge), max(1, config.Height*coverThumbnailEdge/edge)
	output := image.NewNRGBA(image.Rect(0, 0, width, height))
	bounds := source.Bounds()
	for y := range height {
		if ctx.Err() != nil {
			return path
		}
		for x := range width {
			var red, green, blue, alpha uint32
			for _, dy := range []int{1, 3} {
				for _, dx := range []int{1, 3} {
					r, g, b, a := source.At(
						bounds.Min.X+(4*x+dx)*config.Width/(4*width),
						bounds.Min.Y+(4*y+dy)*config.Height/(4*height),
					).RGBA()
					red, green, blue, alpha = red+r, green+g, blue+b, alpha+a
				}
			}
			if alpha != 0 {
				output.SetNRGBA(x, y, color.NRGBA{
					R: uint8(red * 255 / alpha), G: uint8(green * 255 / alpha),
					B: uint8(blue * 255 / alpha), A: uint8(alpha / (4 * 257)),
				})
			}
		}
	}
	var encoded bytes.Buffer
	if format == "jpeg" {
		err = jpeg.Encode(&encoded, output, &jpeg.Options{Quality: 85})
	} else {
		err = (&png.Encoder{CompressionLevel: png.BestSpeed}).Encode(&encoded, output)
	}
	if err != nil || ctx.Err() != nil || encoded.Len() > 1<<20 {
		return path
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	current, err := os.Stat(path)
	if err != nil || !current.ModTime().Equal(original.ModTime()) || current.Size() != original.Size() {
		return path
	}
	key := strings.TrimSuffix(filepath.Base(path), ".img")
	entry, ok := cache.entries[key]
	if !ok {
		return path
	}
	if err := writeNativeCacheFile(target, encoded.Bytes()); err != nil {
		return path
	}
	cache.size += int64(encoded.Len()) - entry.thumbSize
	entry.thumbSize = int64(encoded.Len())
	cache.entries[key] = entry
	cache.prune(key)
	if err := os.Chtimes(target, original.ModTime(), original.ModTime()); err != nil {
		return path
	}
	return target
}
