package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"encoding/json"
	"errors"
	"image"
	_ "image/gif"
	"net/url"

	_ "golang.org/x/image/webp"
)

type imageTransformProvider interface {
	imageTransform(context.Context, string, string) (*nativeImageTransform, error)
	imageTransformRevision() [32]byte
	allowsImageAddress(*url.URL) bool
}

type nativeImageTransform struct {
	Mode  string          `json:"mode"`
	Key   string          `json:"key"`
	IV    string          `json:"iv"`
	Nonce string          `json:"nonce"`
	Limit int             `json:"limit"`
	Steps json.RawMessage `json:"steps,omitempty"`
}

var errInvalidImageTransform = errors.New("模块返回的图片转换参数无效")
var errInvalidTransformedImage = errors.New("图片解码失败：站源未返回有效图片")

type imageTransformDecoder func([]byte) ([]byte, error)

func decodeStrictImageBase64(data []byte) ([]byte, error) {
	if bytes.IndexAny(data, "\r\n") >= 0 {
		return nil, errInvalidTransformedImage
	}
	encoding := base64.RawStdEncoding.Strict()
	if len(data) > 0 && data[len(data)-1] == '=' {
		encoding = base64.StdEncoding.Strict()
	}
	n, err := encoding.Decode(data, data)
	if err != nil {
		return nil, errInvalidTransformedImage
	}
	return data[:n], nil
}

func decodeImageTransformBytes(encoded string, maxBytes int) ([]byte, error) {
	if len(encoded) > base64.StdEncoding.EncodedLen(maxBytes) {
		return nil, errInvalidImageTransform
	}
	decoded, err := decodeStrictImageBase64([]byte(encoded))
	if err != nil || len(decoded) > maxBytes {
		return nil, errInvalidImageTransform
	}
	return decoded, nil
}

func (transform nativeImageTransform) decoder() (imageTransformDecoder, error) {
	if len(transform.Steps) != 0 {
		return transform.chainDecoder()
	}
	switch transform.Mode {
	case "base64":
		if transform.Key != "" || transform.IV != "" || transform.Nonce != "" || transform.Limit != 0 {
			return nil, errInvalidImageTransform
		}
		return decodeStrictImageBase64, nil
	case "xor":
		const maxLimit = 4096
		if transform.IV != "" || transform.Nonce != "" || transform.Limit < 1 || transform.Limit > maxLimit {
			return nil, errInvalidImageTransform
		}
		key, err := decodeImageTransformBytes(transform.Key, 32)
		if err != nil || len(key) == 0 {
			return nil, errInvalidImageTransform
		}
		return func(data []byte) ([]byte, error) {
			for i := range min(transform.Limit, len(data)) {
				data[i] ^= key[i%len(key)]
			}
			return data, nil
		}, nil
	case "aes-cbc", "aes-ctr", "aes-gcm":
		return transform.aesDecoder(32)
	default:
		return nil, errInvalidImageTransform
	}
}

func (transform nativeImageTransform) chainDecoder() (imageTransformDecoder, error) {
	if transform.Mode != "" || transform.Key != "" || transform.IV != "" || transform.Nonce != "" || transform.Limit != 0 {
		return nil, errInvalidImageTransform
	}
	type step struct {
		Mode string `json:"mode"`
		Key  string `json:"key"`
		IV   string `json:"iv"`
	}
	var steps []step
	params := json.NewDecoder(bytes.NewReader(transform.Steps))
	params.DisallowUnknownFields()
	if err := params.Decode(&steps); err != nil || len(steps) != 2 ||
		steps[0].Mode != "aes-cbc" || steps[1] != (step{Mode: "base64"}) {
		return nil, errInvalidImageTransform
	}
	cbc := nativeImageTransform{Mode: steps[0].Mode, Key: steps[0].Key, IV: steps[0].IV}
	decrypt, err := cbc.aesDecoder(16)
	if err != nil {
		return nil, err
	}
	return func(data []byte) ([]byte, error) {
		text, err := decrypt(data)
		if err != nil {
			return nil, err
		}
		return decodeStrictImageBase64(text)
	}, nil
}

func (transform nativeImageTransform) aesDecoder(maxKeyBytes int) (imageTransformDecoder, error) {
	key, err := decodeImageTransformBytes(transform.Key, maxKeyBytes)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(key)
	clear(key)
	if err != nil {
		return nil, errInvalidImageTransform
	}
	if transform.Mode == "aes-gcm" {
		aead, err := cipher.NewGCM(block)
		if err != nil || transform.IV != "" || transform.Limit != 0 {
			return nil, errInvalidImageTransform
		}
		nonce, err := decodeImageTransformBytes(transform.Nonce, aead.NonceSize())
		if err != nil || len(nonce) != aead.NonceSize() {
			return nil, errInvalidImageTransform
		}
		return func(data []byte) ([]byte, error) {
			return aead.Open(data[:0], nonce, data, nil)
		}, nil
	}
	iv, err := decodeImageTransformBytes(transform.IV, aes.BlockSize)
	if err != nil || len(iv) != aes.BlockSize {
		return nil, errInvalidImageTransform
	}
	if transform.Mode == "aes-ctr" {
		if transform.Nonce != "" || transform.Limit != 0 {
			return nil, errInvalidImageTransform
		}
		return func(data []byte) ([]byte, error) {
			cipher.NewCTR(block, iv).XORKeyStream(data, data)
			return data, nil
		}, nil
	}
	return func(data []byte) ([]byte, error) {
		if len(data) == 0 || len(data)%aes.BlockSize != 0 {
			return nil, errInvalidTransformedImage
		}
		cipher.NewCBCDecrypter(block, iv).CryptBlocks(data, data)
		return Pkcs7Unpad(data, aes.BlockSize)
	}, nil
}

func (decode imageTransformDecoder) validatedImage(data []byte) ([]byte, error) {
	plain, err := decode(data)
	if err != nil || !nativeIsCoverImage(plain) {
		return nil, errInvalidTransformedImage
	}
	config, _, err := image.DecodeConfig(bytes.NewReader(plain))
	const maxPixels = 8_000_000
	if err != nil || config.Width < 1 || config.Height < 1 || config.Width > maxPixels/config.Height {
		return nil, errInvalidTransformedImage
	}
	if _, _, err := image.Decode(bytes.NewReader(plain)); err != nil {
		return nil, errInvalidTransformedImage
	}
	return plain, nil
}

func (engine *nativeEngine) loadLiveImage(ctx context.Context, source, kind, address string) (map[string]string, error) {
	switch kind {
	case "live", "avatar", "icon":
	default:
		return nil, errors.New("直播图片类型无效")
	}
	source = canonicalProviderSource(source)
	transform := engine.covers.imageTransformFor(source)
	if transform == nil {
		return map[string]string{}, nil
	}
	imageURL, headers := parseNativeCoverAddress(address)
	if imageURL == nil {
		return nil, errors.New("海报地址无效")
	}
	path, err := engine.covers.loadImage(ctx, coverFetchRequest{
		source: source, address: imageURL, kind: kind,
		referer: nativeCoverReferer(engine.downloader, source, imageURL.String()), headers: headers, transform: transform,
	}, false)
	if err != nil {
		return nil, err
	}
	return map[string]string{"path": path}, nil
}
