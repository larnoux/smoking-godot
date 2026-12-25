use std::fs;
use std::io::{self, Write};
use std::path::PathBuf;

use crate::directories::{Directory, pin};

use super::{Error, LockedStore, require_run_id};

pub struct RunDirectory {
    _parents: Vec<Directory>,
    _run: Directory,
    staging: PathBuf,
    report: PathBuf,
}

impl LockedStore<'_> {
    pub fn begin_run(&self, run_id: &str) -> Result<RunDirectory, Error> {
        require_run_id(run_id)?;
        let mut parents = self.store.directory(&self.store.staging_dir())?;
        parents.extend(self.store.directory(&self.store.reports_dir())?);
        let staging = self.store.staging_dir().join(run_id);
        let report = self.store.reports_dir().join(format!("{run_id}.json"));
        let collision = || {
            Error::at(
                2,
                "run_id_in_use",
                &staging,
                format!(
                    "run id {run_id:?} was used before in {}",
                    self.store.root().display()
                ),
            )
        };
        match fs::symlink_metadata(&report) {
            Ok(_) => return Err(collision()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => (),
            Err(error) => return Err(Error::io(8, "report_unwritable", &report, &error)),
        }
        fs::create_dir(&staging).map_err(|error| {
            if error.kind() == io::ErrorKind::AlreadyExists {
                collision()
            } else {
                Error::io(6, "staging_io", &staging, &error)
            }
        })?;
        let run = pin(&staging).map_err(|error| Error::io(6, "staging_io", &staging, &error))?;
        Ok(RunDirectory {
            _parents: parents,
            _run: run,
            staging,
            report,
        })
    }
}

impl RunDirectory {
    pub fn write_report(&self, data: &[u8]) -> Result<(), Error> {
        self.publish(data)
            .map_err(|error| Error::io(8, "report_unwritable", &self.report, &error))
    }

    fn publish(&self, data: &[u8]) -> io::Result<()> {
        let parent = self.report.parent().ok_or(io::ErrorKind::InvalidInput)?;
        let mut file = tempfile::NamedTempFile::new_in(parent)?;
        file.write_all(data)?;
        file.as_file().sync_all()?;
        file.persist_noclobber(&self.report)?;
        Ok(())
    }

    pub fn close(self) -> io::Result<()> {
        let Self {
            _run: held,
            staging,
            ..
        } = self;
        drop(held);
        crate::cleanup::remove_tree(&staging)
    }
}
