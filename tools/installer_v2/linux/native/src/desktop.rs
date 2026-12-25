// SPDX-License-Identifier: GPL-2.0-or-later
use crate::package::{LAUNCHER, Result};
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::Path;

fn argument(path: &Path) -> Result<String> {
    let value = path.to_str().ok_or("Non-UTF-8 desktop launcher path.")?;
    if value.chars().any(char::is_control) {
        return Err("Control character in desktop path.".into());
    }
    let mut escaped = String::new();
    for ch in value.chars() {
        if ch == '%' {
            escaped.push('%');
        }
        if matches!(ch, '\\' | '"' | '$' | '`') {
            escaped.push('\\');
        }
        escaped.push(ch);
    }
    Ok(format!("\"{}\"", escaped.replace('\\', "\\\\")))
}

pub fn sync(root: &Path, remove: bool) {
    if let Err(error) = update(root, remove) {
        eprintln!("Cannot update desktop entries: {error}");
    }
}

fn update(root: &Path, remove: bool) -> Result<()> {
    let applications = root.parent().unwrap().join("applications");
    if fs::symlink_metadata(&applications).is_ok_and(|m| m.file_type().is_symlink()) {
        return Err(format!("Preserved symbolic link: {}", applications.display()).into());
    }
    if !remove {
        fs::create_dir_all(&applications)?;
    }
    let argument = argument(&root.join(LAUNCHER))?;
    for (action, label) in [("play", "Play"), ("manage", "Manage")] {
        let path = applications.join(format!("smokin-guns-{action}.desktop"));
        let content = format!(
            "[Desktop Entry]\nType=Application\nName={label} Smokin' Guns\nExec={argument} {action}\nTerminal=false\nIcon=applications-games\nCategories=Game;\n"
        );
        let legacy = content.replace("\nTerminal=false\n", "\nTerminal=true\n");
        if fs::symlink_metadata(&path).is_ok_and(|info| info.is_file())
            && fs::read(&path).is_ok_and(|data| data == legacy.as_bytes())
        {
            fs::remove_file(&path)?;
        }
        let result = match fs::symlink_metadata(&path) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                if remove {
                    Ok(())
                } else {
                    OpenOptions::new()
                        .create_new(true)
                        .write(true)
                        .open(&path)
                        .and_then(|mut file| file.write_all(content.as_bytes()))
                }
            }
            Ok(info)
                if info.is_file()
                    && fs::read(&path).is_ok_and(|data| data == content.as_bytes()) =>
            {
                if remove {
                    fs::remove_file(&path)
                } else {
                    Ok(())
                }
            }
            Ok(_) => {
                eprintln!("Preserved existing desktop entry: {}", path.display());
                Ok(())
            }
            Err(error) => Err(error),
        };
        if let Err(error) = result {
            eprintln!("Cannot update desktop entry {}: {error}", path.display());
        }
    }
    Ok(())
}
