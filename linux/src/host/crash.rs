//! Keeps where the app last panicked, for a report that someone allowed. The
//! message stays out of it, because it can quote data. See docs/REPORTS.md.
use std::{
    fs, panic,
    path::{Path, PathBuf},
};

const FILE: &str = "crash.txt";

pub fn watch(folder: &Path) {
    let file = folder.join(FILE);
    let before = panic::take_hook();
    panic::set_hook(Box::new(move |panic| {
        let place = panic.location().map(|at| describe(at.file(), at.line(), at.column()));
        let thread = std::thread::current().name().unwrap_or("unnamed").to_owned();
        let _ = super::storage::write_private(&file, format!("panic\n{}\nthread {thread}", place.unwrap_or_default()).as_bytes());
        before(panic);
    }));
}

/// The end of the path is enough, and the start names a folder of the builder.
fn describe(file: &str, line: u32, column: u32) -> String {
    let mut parts: Vec<_> = file.rsplit('/').take(3).collect();
    parts.reverse();
    format!("{}:{line}:{column}", parts.join("/"))
}

fn path(folder: &Path) -> PathBuf {
    folder.join(FILE)
}

pub fn read(folder: &Path) -> Option<String> {
    fs::read_to_string(path(folder)).ok().filter(|text| !text.trim().is_empty())
}

pub fn clear(folder: &Path) {
    let _ = fs::remove_file(path(folder));
}

/// The distribution and its version, such as "ubuntu 24.04".
pub fn system() -> String {
    let text = fs::read_to_string("/etc/os-release").unwrap_or_default();
    let field = |name: &str| text.lines().find_map(|line| line.strip_prefix(name)?.strip_prefix('=')).unwrap_or_default().trim_matches('"').to_owned();
    let kept = |part: String| part.chars().filter(|c| c.is_ascii_alphanumeric() || "._-".contains(*c)).take(18).collect::<String>();
    let name = format!("{} {}", kept(field("ID")), kept(field("VERSION_ID")));
    if name.trim().is_empty() { "linux".into() } else { name.trim().into() }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_place_never_names_the_folder_of_the_builder() {
        assert_eq!(describe("/home/someone/.cargo/registry/gtk4-0.9/src/window.rs", 4, 2), "gtk4-0.9/src/window.rs:4:2");
        assert_eq!(describe("src/main.rs", 1, 1), "src/main.rs:1:1");
        assert!(!system().is_empty() && system().len() <= 40);
    }
}
