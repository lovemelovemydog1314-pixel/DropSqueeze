#ifndef IMAGE_CODEC_KIT_H
#define IMAGE_CODEC_KIT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t *data;
    size_t len;
} ICBuffer;

uint32_t ic_codec_version(void);
void ic_buffer_free(ICBuffer buf);

// Returns: 0 = OK, 1 = QUALITY_TOO_LOW (caller should fall back to lossless), <0 = error
int32_t ic_quantize_png(
    const uint8_t *rgba,
    uint32_t width,
    uint32_t height,
    uint8_t min_quality,
    uint8_t max_quality,
    uint16_t max_colors,
    float dithering,
    uint8_t speed,
    uint8_t oxipng_level,
    uint8_t strip_metadata,
    uint32_t dpi_x,
    uint32_t dpi_y,
    ICBuffer *out
);

int32_t ic_optimize_png(
    const uint8_t *png_bytes,
    size_t png_len,
    uint8_t level,
    uint8_t strip_metadata,
    ICBuffer *out
);

// rgb is tightly packed RGB8 (3 bytes/pixel), quality in 1..100
int32_t ic_encode_mozjpeg(
    const uint8_t *rgb,
    uint32_t width,
    uint32_t height,
    float quality,
    uint8_t progressive,
    const uint8_t *icc_profile,
    size_t icc_len,
    ICBuffer *out
);

// rgba is tightly packed RGBA8 (4 bytes/pixel), quality in 0..100
int32_t ic_encode_webp(
    const uint8_t *rgba,
    uint32_t width,
    uint32_t height,
    float quality,
    uint8_t lossless,
    ICBuffer *out
);

typedef struct ICGifEncoder ICGifEncoder;

ICGifEncoder *ic_gif_encoder_new(
    uint16_t width,
    uint16_t height,
    uint16_t max_colors,
    uint8_t quality,
    float dithering,
    uint8_t speed,
    uint8_t deduplicate_static
);

int32_t ic_gif_encoder_add_frame(
    ICGifEncoder *enc,
    const uint8_t *rgba,
    size_t rgba_len,
    uint16_t delay_cs
);

int32_t ic_gif_encoder_finish(
    ICGifEncoder *enc,
    ICBuffer *out
);

void ic_gif_encoder_free(ICGifEncoder *enc);

#ifdef __cplusplus
}
#endif

#endif /* IMAGE_CODEC_KIT_H */
