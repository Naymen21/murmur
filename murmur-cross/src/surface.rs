//! Puts the pill's pixels on screen.
//!
//! Windows: a layered window (per-pixel alpha, so the pill has soft rounded edges and the
//! transparent corners are click-through). It never takes focus, so the app you're typing in
//! keeps the cursor.
//!
//! Linux and macOS: softbuffer. The window is exactly the pill's size and opaque.

use std::rc::Rc;
use tiny_skia::Pixmap;
use winit::dpi::PhysicalPosition;
use winit::window::Window;

/// Work area of the primary display in physical pixels: (x, y, width, height).
pub type Area = (i32, i32, i32, i32);

#[cfg(windows)]
mod imp {
    use super::*;
    use std::ffi::c_void;
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{HWND, POINT, SIZE};
    use windows_sys::Win32::Graphics::Gdi::*;
    use windows_sys::Win32::UI::WindowsAndMessaging::*;
    use winit::raw_window_handle::{HasWindowHandle, RawWindowHandle};

    pub struct Surface {
        hwnd: HWND,
        _window: Rc<Window>,
    }

    impl Surface {
        pub fn new(window: Rc<Window>) -> Result<Surface, String> {
            let handle = window.window_handle().map_err(|e| e.to_string())?;
            let RawWindowHandle::Win32(h) = handle.as_raw() else {
                return Err("not a Win32 window".into());
            };
            let hwnd = h.hwnd.get() as HWND;
            unsafe {
                let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
                let add = (WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST) as isize;
                SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex | add);
            }
            Ok(Surface { hwnd, _window: window })
        }

        pub fn present(&mut self, pm: &Pixmap, pos: PhysicalPosition<i32>) {
            let (w, h) = (pm.width() as i32, pm.height() as i32);
            unsafe {
                let screen_dc = GetDC(null_mut());
                let mem_dc = CreateCompatibleDC(screen_dc);
                let mut bmi: BITMAPINFO = std::mem::zeroed();
                bmi.bmiHeader.biSize = std::mem::size_of::<BITMAPINFOHEADER>() as u32;
                bmi.bmiHeader.biWidth = w;
                bmi.bmiHeader.biHeight = -h; // top-down rows
                bmi.bmiHeader.biPlanes = 1;
                bmi.bmiHeader.biBitCount = 32;
                bmi.bmiHeader.biCompression = BI_RGB;
                let mut bits: *mut c_void = null_mut();
                let dib = CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
                if !dib.is_null() && !bits.is_null() {
                    let old = SelectObject(mem_dc, dib);
                    // tiny-skia is premultiplied RGBA; GDI wants premultiplied BGRA.
                    let dst = std::slice::from_raw_parts_mut(bits as *mut u8, (w * h * 4) as usize);
                    for (d, s) in dst.chunks_exact_mut(4).zip(pm.data().chunks_exact(4)) {
                        d[0] = s[2];
                        d[1] = s[1];
                        d[2] = s[0];
                        d[3] = s[3];
                    }
                    let dst_pt = POINT { x: pos.x, y: pos.y };
                    let size = SIZE { cx: w, cy: h };
                    let src_pt = POINT { x: 0, y: 0 };
                    let blend = BLENDFUNCTION {
                        BlendOp: AC_SRC_OVER as u8,
                        BlendFlags: 0,
                        SourceConstantAlpha: 255,
                        AlphaFormat: AC_SRC_ALPHA as u8,
                    };
                    UpdateLayeredWindow(self.hwnd, screen_dc, &dst_pt, &size, mem_dc, &src_pt, 0, &blend, ULW_ALPHA);
                    SelectObject(mem_dc, old);
                    DeleteObject(dib);
                }
                DeleteDC(mem_dc);
                ReleaseDC(null_mut(), screen_dc);
            }
        }

        pub fn set_visible(&mut self, visible: bool) {
            unsafe {
                ShowWindow(self.hwnd, if visible { SW_SHOWNOACTIVATE } else { SW_HIDE });
                if visible {
                    SetWindowPos(self.hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
            }
        }
    }

    /// The primary display minus the taskbar.
    pub fn work_area(_window: &Window) -> Option<Area> {
        unsafe {
            let mon = MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY);
            let mut info: MONITORINFO = std::mem::zeroed();
            info.cbSize = std::mem::size_of::<MONITORINFO>() as u32;
            if GetMonitorInfoW(mon, &mut info) == 0 {
                return None;
            }
            let r = info.rcWork;
            Some((r.left, r.top, r.right - r.left, r.bottom - r.top))
        }
    }
}

#[cfg(not(windows))]
mod imp {
    use super::*;
    use std::num::NonZeroU32;
    use winit::dpi::PhysicalSize;

    pub struct Surface {
        window: Rc<Window>,
        surface: softbuffer::Surface<Rc<Window>, Rc<Window>>,
        _context: softbuffer::Context<Rc<Window>>,
    }

    /// The pill's colour, used behind it because this window is opaque.
    const BACKDROP: (u32, u32, u32) = (20, 20, 20);

    impl Surface {
        pub fn new(window: Rc<Window>) -> Result<Surface, String> {
            let context = softbuffer::Context::new(window.clone()).map_err(|e| e.to_string())?;
            let surface = softbuffer::Surface::new(&context, window.clone()).map_err(|e| e.to_string())?;
            Ok(Surface { window, surface, _context: context })
        }

        pub fn present(&mut self, pm: &Pixmap, pos: PhysicalPosition<i32>) {
            let (w, h) = (pm.width(), pm.height());
            let _ = self.window.request_inner_size(PhysicalSize::new(w, h));
            self.window.set_outer_position(pos);
            let (Some(nw), Some(nh)) = (NonZeroU32::new(w), NonZeroU32::new(h)) else { return };
            if self.surface.resize(nw, nh).is_err() {
                return;
            }
            let Ok(mut buffer) = self.surface.buffer_mut() else { return };
            for (dst, px) in buffer.iter_mut().zip(pm.pixels()) {
                // Composite the premultiplied pixel over the backdrop.
                let a = px.alpha() as u32;
                let blend = |c: u8, b: u32| c as u32 + b * (255 - a) / 255;
                let (r, g, b) = (blend(px.red(), BACKDROP.0), blend(px.green(), BACKDROP.1), blend(px.blue(), BACKDROP.2));
                *dst = (r.min(255) << 16) | (g.min(255) << 8) | b.min(255);
            }
            let _ = buffer.present();
        }

        pub fn set_visible(&mut self, visible: bool) {
            self.window.set_visible(visible);
        }
    }

    /// The primary display, leaving room for panels and menu bars (winit can't report the
    /// exact work area here).
    pub fn work_area(window: &Window) -> Option<Area> {
        let m = window.primary_monitor().or_else(|| window.current_monitor())?;
        let (p, s, scale) = (m.position(), m.size(), m.scale_factor());
        let top = (32.0 * scale) as i32;
        let bottom = (48.0 * scale) as i32;
        Some((p.x, p.y + top, s.width as i32, s.height as i32 - top - bottom))
    }
}

pub use imp::{work_area, Surface};
