use std::ffi::c_void;
use std::io::Cursor;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;
use std::slice;

use libimgquant::RGBA;
use oxipng::{Options, StripChunks};

mod gif_encoder;
pub use gif_encoder::{
    ic_gif_encoder_add_frame, ic_gif_encoder_finish, ic_gif_encoder_free, ic_gif_encoder_new,
    ICGifEncoder,
};

#[repr(C)]
pub struct ICBuffer {
    pub data: *mut u8,
    pub len: usize,
}

impl Default for ICBuffer {
    fn default() -> Self {
        Self {
            data: ptr::null_mut(),
            len: 0,
        }
    }
}

pub(crate) fn into_ic_buffer(mut vec: Vec<u8>) -> ICBuffer {
    vec.shrink_to_fit();
    let len = vec.len();
    let ptr = vec.as_mut_ptr();
    std::mem::forget(vec);
    ICBuffer { data: ptr, len }
}

#[no_mangle]
pub extern "C" fn ic_codec_version() -> u32 {
    2
}

#[no_mangle]
pub extern "C" fn ic_buffer_free(buf: ICBuffer) {
    if !buf.data.is_null() && buf.len > 0 {
        unsafe {
            let _ = Vec::from_raw_parts(buf.data, buf.len, buf.len);
        }
    }
}

fn write_indexed_png(
    palette: &[RGBA],
    indices: &[u8],
    width: u32,
    height: u32,
    strip_metadata: bool,
    dpi_x: u32,
    dpi_y: u32,
) -> Result<Vec<u8>, i32> {
    if palette.is_empty() || palette.len() > 256 {
        return Err(-2);
    }

    // Reorder palette so semi-transparent entries appear first, allowing a trimmed tRNS chunk.
    let mut order: Vec<usize> = (0..palette.len()).collect();
    order.sort_by_key(|&i| if palette[i].a < 255 { 0u8 } else { 1u8 });

    let mut remap = [0u8; 256];
    let mut sorted_palette = Vec::with_capacity(palette.len());
    for (new_idx, &old_idx) in order.iter().enumerate() {
        remap[old_idx] = new_idx as u8;
        sorted_palette.push(palette[old_idx]);
    }

    let remapped_indices: Vec<u8> = indices.iter().map(|&idx| remap[idx as usize]).collect();

    let mut rgb_palette = Vec::with_capacity(sorted_palette.len() * 3);
    let mut trns_alpha = Vec::new();
    let mut last_non_opaque: Option<usize> = None;
    for (i, c) in sorted_palette.iter().enumerate() {
        rgb_palette.push(c.r);
        rgb_palette.push(c.g);
        rgb_palette.push(c.b);
        if c.a < 255 {
            last_non_opaque = Some(i);
        }
    }
    if let Some(last_idx) = last_non_opaque {
        for c in &sorted_palette[..=last_idx] {
            trns_alpha.push(c.a);
        }
    }

    let mut raw_png = Vec::new();
    {
        let mut encoder = png::Encoder::new(Cursor::new(&mut raw_png), width, height);
        encoder.set_color(png::ColorType::Indexed);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_compression(png::Compression::Fast);
        encoder.set_palette(rgb_palette);
        if !trns_alpha.is_empty() {
            encoder.set_trns(trns_alpha);
        }
        if !strip_metadata && dpi_x > 0 && dpi_y > 0 {
            let ppm_x = ((dpi_x as f64) * 39.37007874).round() as u32;
            let ppm_y = ((dpi_y as f64) * 39.37007874).round() as u32;
            encoder.set_pixel_dims(Some(png::PixelDimensions {
                xppu: ppm_x,
                yppu: ppm_y,
                unit: png::Unit::Meter,
            }));
        }
        if !strip_metadata {
            encoder.set_source_srgb(png::SrgbRenderingIntent::Perceptual);
        }

        let mut writer = encoder.write_header().map_err(|_| -3)?;
        writer
            .write_image_data(&remapped_indices)
            .map_err(|_| -4)?;
    }

    Ok(raw_png)
}

#[no_mangle]
pub extern "C" fn ic_quantize_png(
    rgba: *const u8,
    width: u32,
    height: u32,
    min_quality: u8,
    max_quality: u8,
    max_colors: u16,
    dithering: f32,
    speed: u8,
    oxipng_level: u8,
    strip_metadata: u8,
    dpi_x: u32,
    dpi_y: u32,
    out: *mut ICBuffer,
) -> i32 {
    if rgba.is_null() || out.is_null() || width == 0 || height == 0 {
        return -1;
    }

    let result = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, i32> {
        let w = width as usize;
        let h = height as usize;
        let pixel_count = w.checked_mul(h).ok_or(-1)?;
        let byte_len = pixel_count.checked_mul(4).ok_or(-1)?;
        let bytes = unsafe { slice::from_raw_parts(rgba, byte_len) };

        let pixels: Vec<RGBA> = bytes
            .chunks_exact(4)
            .map(|px| RGBA::new(px[0], px[1], px[2], px[3]))
            .collect();

        let mut attr = libimgquant::new();
        attr.set_speed(i32::from(speed.clamp(1, 10))).map_err(|_| -5)?;
        attr.set_max_colors(u32::from(max_colors.clamp(2, 256)))
            .map_err(|_| -5)?;
        let min_q = min_quality.min(max_quality);
        attr.set_quality(min_q, max_quality.max(min_q))
            .map_err(|_| -5)?;

        let mut img = attr
            .new_image(pixels, w, h, 0.0)
            .map_err(|_| -6)?;

        let mut qres = match attr.quantize(&mut img) {
            Ok(res) => res,
            Err(libimgquant::Error::QualityTooLow) => return Err(1),
            Err(_) => return Err(-7),
        };

        let _ = qres.set_dithering_level(dithering.clamp(0.0, 1.0));
        let (palette, indices) = qres.remapped(&mut img).map_err(|_| -8)?;

        let strip = strip_metadata != 0;
        let raw_png = write_indexed_png(
            &palette,
            &indices,
            width,
            height,
            strip,
            dpi_x,
            dpi_y,
        )?;

        let mut opts = Options::from_preset(oxipng_level.clamp(1, 4));
        opts.strip = if strip {
            StripChunks::Safe
        } else {
            StripChunks::None
        };
        opts.palette_reduction = true;
        opts.bit_depth_reduction = true;

        oxipng::optimize_from_memory(&raw_png, &opts).or(Ok(raw_png))
    }));

    match result {
        Ok(Ok(bytes)) => {
            unsafe {
                *out = into_ic_buffer(bytes);
            }
            0
        }
        Ok(Err(code)) => code,
        Err(_) => -99,
    }
}

#[no_mangle]
pub extern "C" fn ic_optimize_png(
    png_bytes: *const u8,
    png_len: usize,
    level: u8,
    strip_metadata: u8,
    out: *mut ICBuffer,
) -> i32 {
    if png_bytes.is_null() || png_len == 0 || out.is_null() {
        return -1;
    }

    let result = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, i32> {
        let input = unsafe { slice::from_raw_parts(png_bytes, png_len) };
        let mut opts = Options::from_preset(level.clamp(1, 4));
        opts.strip = if strip_metadata != 0 {
            StripChunks::Safe
        } else {
            StripChunks::None
        };
        oxipng::optimize_from_memory(input, &opts).map_err(|_| -2)
    }));

    match result {
        Ok(Ok(bytes)) => {
            unsafe {
                *out = into_ic_buffer(bytes);
            }
            0
        }
        Ok(Err(code)) => code,
        Err(_) => -99,
    }
}

#[no_mangle]
pub extern "C" fn ic_encode_mozjpeg(
    rgb: *const u8,
    width: u32,
    height: u32,
    quality: f32,
    progressive: u8,
    icc_profile: *const u8,
    icc_len: usize,
    out: *mut ICBuffer,
) -> i32 {
    if rgb.is_null() || out.is_null() || width == 0 || height == 0 {
        return -1;
    }

    let result = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, i32> {
        let w = width as usize;
        let h = height as usize;
        let byte_len = w.checked_mul(h).and_then(|n| n.checked_mul(3)).ok_or(-1)?;
        let pixels = unsafe { slice::from_raw_parts(rgb, byte_len) };

        let mut comp = mozjpeg::Compress::new(mozjpeg::ColorSpace::JCS_RGB);
        comp.set_size(w, h);
        comp.set_quality(quality.clamp(1.0, 100.0));
        if progressive != 0 {
            comp.set_progressive_mode();
            comp.set_optimize_scans(true);
        }
        comp.set_optimize_coding(true);

        let mut comp = comp.start_compress(Vec::new()).map_err(|_| -2)?;

        if !icc_profile.is_null() && icc_len > 0 {
            let icc = unsafe { slice::from_raw_parts(icc_profile, icc_len) };
            // ICC profile marker APP2 max payload after 14-byte header is 65519 bytes.
            const HEADER_PREFIX: &[u8; 12] = b"ICC_PROFILE\0";
            const MAX_CHUNK: usize = 65_519;
            let total_chunks = (icc.len() + MAX_CHUNK - 1) / MAX_CHUNK;
            if total_chunks <= 255 {
                for (index, chunk) in icc.chunks(MAX_CHUNK).enumerate() {
                    let mut marker_data = Vec::with_capacity(14 + chunk.len());
                    marker_data.extend_from_slice(HEADER_PREFIX);
                    marker_data.push((index + 1) as u8);
                    marker_data.push(total_chunks as u8);
                    marker_data.extend_from_slice(chunk);
                    let _ = comp.write_marker(mozjpeg::Marker::APP(2), &marker_data);
                }
            }
        }

        comp.write_scanlines(pixels).map_err(|_| -3)?;
        comp.finish().map_err(|_| -4)
    }));

    match result {
        Ok(Ok(bytes)) => {
            unsafe {
                *out = into_ic_buffer(bytes);
            }
            0
        }
        Ok(Err(code)) => code,
        Err(_) => -99,
    }
}

#[no_mangle]
pub extern "C" fn ic_encode_webp(
    rgba: *const u8,
    width: u32,
    height: u32,
    quality: f32,
    lossless: u8,
    out: *mut ICBuffer,
) -> i32 {
    if rgba.is_null() || out.is_null() || width == 0 || height == 0 {
        return -1;
    }

    let result = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, i32> {
        let w = i32::try_from(width).map_err(|_| -1)?;
        let h = i32::try_from(height).map_err(|_| -1)?;
        let stride = w.checked_mul(4).ok_or(-1)?;
        let mut out_ptr: *mut u8 = ptr::null_mut();

        let len = unsafe {
            if lossless != 0 {
                libwebp_sys::WebPEncodeLosslessRGBA(rgba, w, h, stride, &mut out_ptr)
            } else {
                libwebp_sys::WebPEncodeRGBA(
                    rgba,
                    w,
                    h,
                    stride,
                    quality.clamp(0.0, 100.0),
                    &mut out_ptr,
                )
            }
        };

        if len == 0 || out_ptr.is_null() {
            return Err(-2);
        }

        let bytes = unsafe {
            let slice_bytes = slice::from_raw_parts(out_ptr, len);
            let vec = slice_bytes.to_vec();
            libwebp_sys::WebPFree(out_ptr as *mut c_void);
            vec
        };
        Ok(bytes)
    }));

    match result {
        Ok(Ok(bytes)) => {
            unsafe {
                *out = into_ic_buffer(bytes);
            }
            0
        }
        Ok(Err(code)) => code,
        Err(_) => -99,
    }
}
