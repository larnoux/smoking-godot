#![deny(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

mod installer;

use std::io;
use std::process::ExitCode;

use sg_installer::{cli, process};

fn main() -> ExitCode {
    let mut diagnostics = io::stderr();
    #[cfg(windows)]
    if let Err(error) = process::enter_kill_on_close_job() {
        cli::diagnostic(
            &mut diagnostics,
            &format!("cannot join installer job: {error}"),
        );
    }
    let cancel = process::CancelToken::default();
    let signal = cancel.clone();
    if let Err(error) = ctrlc::set_handler(move || signal.cancel()) {
        cli::diagnostic(
            &mut diagnostics,
            &format!("cannot register cancel handler: {error}"),
        );
    }
    let mut installer = installer::Installer::discover(cancel.clone());
    let args = std::env::args_os().skip(1).collect::<Vec<_>>();
    cli::run(
        &args,
        &mut installer,
        &mut io::stdout(),
        &mut diagnostics,
        cancel,
        Some(Box::new(io::stdin())),
    )
    .into()
}
