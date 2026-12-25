use std::io::{self, Write};
use std::sync::Mutex;

use serde_json::{Value, json};

use crate::python_json::{Style, dumps};

pub const EVENT_SCHEMA: &str = "sg.content.event/1";

pub struct EventWriter<'a> {
    inner: Mutex<State<'a>>,
    run_id: String,
}

struct State<'a> {
    stream: &'a mut (dyn Write + Send),
    sequence: u64,
    terminal: bool,
}

impl<'a> EventWriter<'a> {
    pub fn new(stream: &'a mut (dyn Write + Send), run_id: String) -> Self {
        Self {
            inner: Mutex::new(State {
                stream,
                sequence: 0,
                terminal: false,
            }),
            run_id,
        }
    }

    #[must_use]
    pub fn run_id(&self) -> &str {
        &self.run_id
    }

    pub fn emit(&self, phase: &str, fields: Value) -> io::Result<()> {
        let mut state = self
            .inner
            .lock()
            .map_err(|_| io::Error::other("event writer is poisoned"))?;
        if state.terminal {
            return Err(io::Error::other("event after the terminal event"));
        }
        if phase == "result" {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "use result() for the terminal event",
            ));
        }
        self.write(&mut state, phase, fields)
    }

    pub fn result(&self, exit_code: u8, reason: Option<&str>, mut fields: Value) -> io::Result<()> {
        let mut state = self
            .inner
            .lock()
            .map_err(|_| io::Error::other("event writer is poisoned"))?;
        if state.terminal {
            return Ok(());
        }
        if !fields.is_object() {
            fields = json!({});
        }
        fields["exit_code"] = json!(exit_code);
        fields["status"] = json!(status_name(exit_code));
        if let Some(reason) = reason {
            fields["reason"] = json!(reason);
        }
        self.write(&mut state, "result", fields)?;
        state.terminal = true;
        Ok(())
    }

    fn write(&self, state: &mut State<'_>, phase: &str, fields: Value) -> io::Result<()> {
        let mut event = json!({"schema": EVENT_SCHEMA, "run_id": self.run_id, "sequence": state.sequence, "phase": phase});
        if let Value::Object(fields) = fields {
            for (key, value) in fields {
                if !value.is_null()
                    && !matches!(key.as_str(), "schema" | "run_id" | "sequence" | "phase")
                {
                    event[key] = value;
                }
            }
        }
        let mut encoded = dumps(
            &event,
            Style {
                sorted: false,
                ascii: true,
                indent: None,
                compact: true,
            },
        )
        .map_err(io::Error::other)?;
        state.sequence += 1;
        encoded.push('\n');
        let _written = state
            .stream
            .write_all(encoded.as_bytes())
            .and_then(|()| state.stream.flush());
        Ok(())
    }
}

#[must_use]
pub const fn status_name(exit_code: u8) -> &'static str {
    match exit_code {
        0 => "ok",
        2 => "invalid_request",
        3 => "input_error",
        4 => "conversion_failed",
        5 => "integrity_failure",
        6 => "busy",
        7 => "cancelled",
        8 => "internal_failure",
        _ => "unknown",
    }
}

pub fn diagnostic(stream: &mut dyn Write, message: &str) {
    let message = message.trim_end_matches('\n');
    let _written = writeln!(stream, "{message}").and_then(|()| stream.flush());
}
