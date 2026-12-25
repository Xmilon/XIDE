//! The driver's compiled pipelines, kept in a file from one start to the next:
//! a checksum, then what vkGetPipelineCacheData returned.

use ash::vk;
use std::path::{Path, PathBuf};

/// One file per device: the driver takes only its own data.
pub fn path(p: &vk::PhysicalDeviceProperties) -> Option<PathBuf> {
    let folder = |name| std::env::var_os(name).map(PathBuf::from).filter(|p| p.is_absolute());
    let base = folder("XDG_CACHE_HOME").or_else(|| if cfg!(windows) { folder("LOCALAPPDATA") } else { folder("HOME").map(|h| h.join(".cache")) })?;
    Some(base.join("xide").join(format!("pipelines-{:04x}-{:04x}", p.vendor_id, p.device_id)))
}

fn checksum(data: &[u8]) -> [u8; 8] {
    data.iter().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ *b as u64).wrapping_mul(0x100_0000_01b3)).to_le_bytes()
}

/// The saved data; none when it is missing, damaged or from another driver.
pub fn load(path: &Path, p: &vk::PhysicalDeviceProperties) -> Option<Vec<u8>> {
    let mut data = std::fs::read(path).ok()?;
    if data.len() < 8 + 32 { return None }
    let sum: Vec<u8> = data.drain(..8).collect();
    // VkPipelineCacheHeaderVersionOne: its length, version, vendor, device, driver.
    let word = |i: usize| u32::from_le_bytes(data[4 * i..4 * i + 4].try_into().unwrap());
    let ours = word(0) >= 32 && word(1) == 1 && word(2) == p.vendor_id && word(3) == p.device_id && data[16..32] == p.pipeline_cache_uuid;
    (ours && sum == checksum(&data)).then_some(data)
}

/// Replaces the file in one step, so that no reader sees half of it.
pub fn save(path: &Path, data: &[u8]) -> std::io::Result<()> {
    if let Some(folder) = path.parent() { std::fs::create_dir_all(folder)? }
    let new = path.with_extension(format!("{}.new", std::process::id()));
    std::fs::write(&new, [&checksum(data), data].concat())
        .and_then(|_| std::fs::rename(&new, path))
        .inspect_err(|_| { let _ = std::fs::remove_file(&new); })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_whole_files_of_the_same_driver_are_used() {
        let mut p = vk::PhysicalDeviceProperties { vendor_id: 7, device_id: 9, pipeline_cache_uuid: [3; 16], ..Default::default() };
        let mut data: Vec<u8> = [32u32, 1, 7, 9].iter().flat_map(|v| v.to_le_bytes()).chain([3; 16]).collect();
        data.extend([1, 2, 3]);
        let folder = std::env::temp_dir().join(format!("xide-render-test-{}", std::process::id()));
        let file = folder.join("a/pipelines");
        assert_eq!(load(&file, &p), None);
        save(&file, &data).unwrap();
        assert_eq!(load(&file, &p).as_ref(), Some(&data));
        p.pipeline_cache_uuid[15] = 4;
        assert_eq!(load(&file, &p), None);
        p.pipeline_cache_uuid[15] = 3;
        let whole = std::fs::read(&file).unwrap();
        for cut in [0, 5, 20, whole.len() - 1] {
            std::fs::write(&file, &whole[..cut]).unwrap();
            assert_eq!(load(&file, &p), None);
        }
        assert_eq!(std::fs::read_dir(file.parent().unwrap()).unwrap().count(), 1);
        std::fs::remove_dir_all(folder).unwrap();
    }
}
