//! Free space where a download will go.
use std::path::Path;

/// Bytes this person can still write in `folder`, which may not exist yet. None when it can't be told.
pub fn free(folder: &str) -> Option<u64> {
    let mut p = Path::new(folder);
    while !p.exists() {
        p = p.parent()?;
    }
    ask(p)
}

#[cfg(windows)]
fn ask(p: &Path) -> Option<u64> {
    use std::os::windows::ffi::OsStrExt;
    let w: Vec<u16> = p.as_os_str().encode_wide().chain([0]).collect();
    let mut n = 0u64;
    // SAFETY: `w` ends with a zero and `n` outlives the call; the two other results are not wanted.
    let ok = unsafe { windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW(w.as_ptr(), &mut n, std::ptr::null_mut(), std::ptr::null_mut()) };
    (ok != 0).then_some(n)
}

#[cfg(not(windows))]
fn ask(p: &Path) -> Option<u64> {
    use std::os::unix::ffi::OsStrExt;
    let c = std::ffi::CString::new(p.as_os_str().as_bytes()).ok()?;
    // SAFETY: a zeroed statvfs is valid, `c` ends with a zero, and it is only read after success.
    unsafe {
        let mut s: libc::statvfs = std::mem::zeroed();
        (libc::statvfs(c.as_ptr(), &mut s) == 0).then(|| s.f_bavail as u64 * s.f_frsize as u64)
    }
}
