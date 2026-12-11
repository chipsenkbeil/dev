use std::path::Path;

use mlua::{Lua, Table};
use sysinfo::{CpuRefreshKind, ProcessRefreshKind, ProcessesToUpdate, System, UpdateKind};

use crate::{native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "sys";

native_struct! {
    /// A process found by its working folder.
    pub struct Process {
        /// The process id.
        pub pid: u32,
        /// The process name, as the system keeps it.
        pub command: String,
    }
}

/// Creates the `dev.sys` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    os_name::register(lua, NAME, &table)?;
    os_version::register(lua, NAME, &table)?;
    cpu_count::register(lua, NAME, &table)?;
    total_memory::register(lua, NAME, &table)?;
    free_memory::register(lua, NAME, &table)?;
    hostname::register(lua, NAME, &table)?;
    processes_in::register(lua, NAME, &table)?;
    Ok(table)
}

/// Reads a system with nothing loaded, raising in Luau when the host has none.
fn system() -> mlua::Result<System> {
    System::new().map_err(|error| mlua::Error::runtime(format!("cannot read the system: {error}")))
}

/// Reads the memory of the system.
fn memory() -> mlua::Result<System> {
    let mut system = system()?;
    system.refresh_memory();
    Ok(system)
}

/// Lists the processes whose working folder is `dir` or inside it, by process id.
fn processes_under(dir: &Path) -> mlua::Result<Vec<Process>> {
    let mut system = system()?;
    system.refresh_processes_specifics(
        ProcessesToUpdate::All,
        true,
        ProcessRefreshKind::nothing().with_cwd(UpdateKind::Always),
    );
    let mut found: Vec<Process> = system
        .processes()
        .values()
        .filter(|process| process.thread_kind().is_none())
        .filter(|process| process.cwd().is_some_and(|cwd| cwd.starts_with(dir)))
        .map(|process| Process {
            pid: process.pid().as_u32(),
            command: process.name().to_string_lossy().into_owned(),
        })
        .collect();
    found.sort_by_key(|process| process.pid);
    Ok(found)
}

native_fn! {
    /// Returns the OS name, such as `Arch Linux` or `macOS`, or `nil` when unknown.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn os_name(_lua: &Lua) -> mlua::Result<Option<String>> {
        Ok(System::name().ok())
    }
}

native_fn! {
    /// Returns the OS version, or `nil` when unknown.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn os_version(_lua: &Lua) -> mlua::Result<Option<String>> {
        Ok(System::os_version().ok())
    }
}

native_fn! {
    /// Returns the number of logical CPUs.
    ///
    /// # Errors
    ///
    /// Raises when the host cannot be read.
    pub fn cpu_count(_lua: &Lua) -> mlua::Result<usize> {
        let mut system = system()?;
        system.refresh_cpu_list(CpuRefreshKind::everything());
        Ok(system.cpus().len())
    }
}

native_fn! {
    /// Returns the installed memory in bytes.
    ///
    /// # Errors
    ///
    /// Raises when the host cannot be read.
    pub fn total_memory(_lua: &Lua) -> mlua::Result<u64> {
        Ok(memory()?.total_memory())
    }
}

native_fn! {
    /// Returns the memory a program can still use, in bytes.
    ///
    /// # Errors
    ///
    /// Raises when the host cannot be read.
    pub fn free_memory(_lua: &Lua) -> mlua::Result<u64> {
        Ok(memory()?.available_memory())
    }
}

native_fn! {
    /// Returns the host name, or `nil` when unknown.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn hostname(_lua: &Lua) -> mlua::Result<Option<String>> {
        Ok(System::host_name().ok())
    }
}

native_fn! {
    /// Lists the processes whose working folder is `dir` or inside it.
    ///
    /// # Errors
    ///
    /// Raises when the host cannot be read.
    pub fn processes_in(_lua: &Lua, dir: String) -> mlua::Result<Vec<Process>> {
        processes_under(Path::new(&dir))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn memory_should_report_a_total_and_no_more_free_than_the_total() {
        let system = memory().unwrap();
        assert!(system.total_memory() > 0);
        assert!(system.available_memory() > 0);
        assert!(system.available_memory() <= system.total_memory());
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn processes_under_should_list_processes_and_never_their_threads() {
        let cwd = std::env::current_dir().unwrap();
        for process in processes_under(&cwd).unwrap() {
            let status = std::fs::read_to_string(format!("/proc/{}/status", process.pid));
            let Ok(status) = status else { continue };
            let group = status
                .lines()
                .find_map(|line| line.strip_prefix("Tgid:"))
                .map(str::trim);
            assert_eq!(group, Some(process.pid.to_string().as_str()));
        }
    }

    #[test]
    fn processes_under_should_find_this_process_by_its_working_folder() {
        let cwd = std::env::current_dir().unwrap();
        let found = processes_under(&cwd).unwrap();
        assert!(
            found
                .iter()
                .any(|process| process.pid == std::process::id())
        );
    }

    #[test]
    fn processes_under_should_find_nothing_in_a_folder_no_process_uses() {
        let found = processes_under(Path::new("/dev/no/such/folder")).unwrap();
        assert!(found.is_empty());
    }
}
