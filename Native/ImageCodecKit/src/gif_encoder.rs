use std::borrow::Cow;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::slice;

use gif::{DisposalMethod, Encoder, Frame, Repeat};
use libimgquant::{Histogram, RGBA};

use crate::{into_ic_buffer, ICBuffer};

struct StoredFrame {
    pixels: Vec<RGBA>,
    delay_cs: u16,
}

pub struct ICGifEncoder {
    width: u16,
    height: u16,
    max_colors: u16,
    quality: u8,
    dithering: f32,
    speed: u8,
    deduplicate_static: bool,
    frames: Vec<StoredFrame>,
}

fn frames_nearly_identical(a: &[RGBA], b: &[RGBA]) -> bool {
    if a.len() != b.len() || a.is_empty() {
        return false;
    }
    let step = if a.len() > 65_536 { 4 } else { 1 };
    let mut sum_diff: u64 = 0;
    let mut count: u64 = 0;
    for i in (0..a.len()).step_by(step) {
        let dr = a[i].r.abs_diff(b[i].r);
        let dg = a[i].g.abs_diff(b[i].g);
        let db = a[i].b.abs_diff(b[i].b);
        let max_c = dr.max(dg).max(db);
        if max_c > 2 {
            return false;
        }
        sum_diff += u64::from(dr) + u64::from(dg) + u64::from(db);
        count += 3;
    }
    // Mean absolute channel difference < 0.25 (on 0..255 scale).
    sum_diff * 4 < count
}

impl ICGifEncoder {
    fn encode_all(&self) -> Result<Vec<u8>, i32> {
        if self.frames.is_empty() {
            return Err(-2);
        }
        let w = usize::from(self.width);
        let h = usize::from(self.height);
        if w == 0 || h == 0 {
            return Err(-1);
        }

        let mut attr = libimgquant::new();
        attr.set_speed(i32::from(self.speed.clamp(1, 10)))
            .map_err(|_| -5)?;
        attr.set_max_colors(u32::from(self.max_colors.clamp(2, 255)))
            .map_err(|_| -5)?;
        let max_q = self.quality.clamp(30, 100);
        attr.set_quality(0, max_q).map_err(|_| -5)?;

        let mut hist = Histogram::new(&attr);
        let frame_count = self.frames.len();
        let sample_count = frame_count.min(24);
        let mut last_sampled_idx = usize::MAX;
        for s in 0..sample_count {
            let idx = if sample_count == 1 {
                0
            } else {
                (s * (frame_count - 1)) / (sample_count - 1)
            };
            if idx == last_sampled_idx {
                continue;
            }
            last_sampled_idx = idx;
            let mut img = attr
                .new_image_borrowed(&self.frames[idx].pixels, w, h, 0.0)
                .map_err(|_| -6)?;
            hist.add_image(&attr, &mut img).map_err(|_| -6)?;
        }

        let mut qres = hist.quantize(&attr).map_err(|_| -7)?;
        let _ = qres.set_dithering_level(self.dithering.clamp(0.0, 1.0));

        let palette_rgba = qres.palette();
        if palette_rgba.is_empty() || palette_rgba.len() > 255 {
            return Err(-7);
        }
        let transparent_idx = palette_rgba.len() as u8;
        let mut global_rgb_palette = Vec::with_capacity((palette_rgba.len() + 1) * 3);
        for c in palette_rgba {
            global_rgb_palette.push(c.r);
            global_rgb_palette.push(c.g);
            global_rgb_palette.push(c.b);
        }
        // Reserved slot for transparent diff pixels.
        global_rgb_palette.extend_from_slice(&[0, 0, 0]);

        let mut quantized_frames: Vec<(Vec<u8>, u16)> = Vec::with_capacity(frame_count);
        for stored in &self.frames {
            let mut img = attr
                .new_image_borrowed(&stored.pixels, w, h, 0.0)
                .map_err(|_| -8)?;
            let mut indices = vec![0u8; w * h];
            qres.remap_into(&mut img, &mut indices).map_err(|_| -8)?;
            if self.deduplicate_static {
                if let Some((prev_indices, prev_delay)) = quantized_frames.last_mut() {
                    if *prev_indices == indices {
                        *prev_delay = prev_delay.saturating_add(stored.delay_cs);
                        continue;
                    }
                }
            }
            quantized_frames.push((indices, stored.delay_cs));
        }

        let mut output_bytes = Vec::new();
        {
            let mut encoder =
                Encoder::new(&mut output_bytes, self.width, self.height, &global_rgb_palette)
                    .map_err(|_| -9)?;
            encoder.set_repeat(Repeat::Infinite).map_err(|_| -9)?;

            let (first_indices, first_delay) = &quantized_frames[0];
            let first_frame = Frame {
                delay: *first_delay,
                dispose: DisposalMethod::Keep,
                transparent: None,
                needs_user_input: false,
                top: 0,
                left: 0,
                width: self.width,
                height: self.height,
                interlaced: false,
                palette: None,
                buffer: Cow::Borrowed(first_indices),
            };
            encoder.write_frame(&first_frame).map_err(|_| -10)?;

            let mut prev_canvas = first_indices.clone();

            for (cur_indices, delay_cs) in quantized_frames.iter().skip(1) {
                let mut min_x = w;
                let mut min_y = h;
                let mut max_x = 0usize;
                let mut max_y = 0usize;
                let mut changed = false;

                for y in 0..h {
                    let row_offset = y * w;
                    for x in 0..w {
                        let idx = row_offset + x;
                        if cur_indices[idx] != prev_canvas[idx] {
                            changed = true;
                            if x < min_x {
                                min_x = x;
                            }
                            if x > max_x {
                                max_x = x;
                            }
                            if y < min_y {
                                min_y = y;
                            }
                            if y > max_y {
                                max_y = y;
                            }
                        }
                    }
                }

                if !changed {
                    let tiny = [transparent_idx];
                    let frame = Frame {
                        delay: *delay_cs,
                        dispose: DisposalMethod::Keep,
                        transparent: Some(transparent_idx),
                        needs_user_input: false,
                        top: 0,
                        left: 0,
                        width: 1,
                        height: 1,
                        interlaced: false,
                        palette: None,
                        buffer: Cow::Borrowed(&tiny),
                    };
                    encoder.write_frame(&frame).map_err(|_| -10)?;
                    continue;
                }

                let box_w = max_x - min_x + 1;
                let box_h = max_y - min_y + 1;
                let mut sub_buffer = Vec::with_capacity(box_w * box_h);

                for y in min_y..=max_y {
                    let row_offset = y * w;
                    for x in min_x..=max_x {
                        let idx = row_offset + x;
                        let new_px = cur_indices[idx];
                        if new_px == prev_canvas[idx] {
                            sub_buffer.push(transparent_idx);
                        } else {
                            sub_buffer.push(new_px);
                            prev_canvas[idx] = new_px;
                        }
                    }
                }

                let frame = Frame {
                    delay: *delay_cs,
                    dispose: DisposalMethod::Keep,
                    transparent: Some(transparent_idx),
                    needs_user_input: false,
                    top: min_y as u16,
                    left: min_x as u16,
                    width: box_w as u16,
                    height: box_h as u16,
                    interlaced: false,
                    palette: None,
                    buffer: Cow::Owned(sub_buffer),
                };
                encoder.write_frame(&frame).map_err(|_| -10)?;
            }
        }

        Ok(output_bytes)
    }
}

#[no_mangle]
pub extern "C" fn ic_gif_encoder_new(
    width: u16,
    height: u16,
    max_colors: u16,
    quality: u8,
    dithering: f32,
    speed: u8,
    deduplicate_static: u8,
) -> *mut ICGifEncoder {
    if width == 0 || height == 0 {
        return std::ptr::null_mut();
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        Box::into_raw(Box::new(ICGifEncoder {
            width,
            height,
            max_colors: max_colors.clamp(2, 255),
            quality,
            dithering,
            speed,
            deduplicate_static: deduplicate_static != 0,
            frames: Vec::new(),
        }))
    }));
    result.unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn ic_gif_encoder_add_frame(
    enc: *mut ICGifEncoder,
    rgba: *const u8,
    rgba_len: usize,
    delay_cs: u16,
) -> i32 {
    if enc.is_null() || rgba.is_null() {
        return -1;
    }
    let result = catch_unwind(AssertUnwindSafe(|| -> i32 {
        let encoder = unsafe { &mut *enc };
        let expected_pixels = usize::from(encoder.width) * usize::from(encoder.height);
        let expected_bytes = expected_pixels * 4;
        if rgba_len != expected_bytes || expected_pixels == 0 {
            return -1;
        }
        let bytes = unsafe { slice::from_raw_parts(rgba, rgba_len) };
        let pixels: Vec<RGBA> = bytes
            .chunks_exact(4)
            .map(|px| RGBA::new(px[0], px[1], px[2], 255))
            .collect();
        let clamped_delay = delay_cs.max(2);

        if encoder.deduplicate_static {
            if let Some(prev) = encoder.frames.last_mut() {
                if frames_nearly_identical(&prev.pixels, &pixels) {
                    prev.delay_cs = prev.delay_cs.saturating_add(clamped_delay);
                    return 0;
                }
            }
        }

        encoder.frames.push(StoredFrame {
            pixels,
            delay_cs: clamped_delay,
        });
        0
    }));
    result.unwrap_or(-99)
}

#[no_mangle]
pub extern "C" fn ic_gif_encoder_finish(enc: *mut ICGifEncoder, out: *mut ICBuffer) -> i32 {
    if enc.is_null() || out.is_null() {
        return -1;
    }
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, i32> {
        let encoder = unsafe { &*enc };
        encoder.encode_all()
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
pub extern "C" fn ic_gif_encoder_free(enc: *mut ICGifEncoder) {
    if !enc.is_null() {
        unsafe {
            drop(Box::from_raw(enc));
        }
    }
}
