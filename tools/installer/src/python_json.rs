use std::fmt::Write;

use serde_json::{Map, Number, Value};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("JSON number is outside the finite f64 range")]
    JsonNumber,
    #[error("could not format JSON: {0}")]
    Format(#[from] std::fmt::Error),
    #[error("JSON nesting or indentation exceeds the supported limit")]
    Depth,
}

#[derive(Clone, Copy, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Style {
    pub sorted: bool,
    pub ascii: bool,
    pub indent: Option<usize>,
    pub compact: bool,
}

pub const GRAPH: Style = Style {
    sorted: true,
    ascii: true,
    indent: None,
    compact: false,
};

pub fn dumps(value: &Value, style: Style) -> Result<String, Error> {
    let mut output = String::new();
    style.value(&mut output, value, 0)?;
    Ok(output)
}

pub(crate) fn encode(object: &Map<String, Value>) -> Result<String, Error> {
    let mut output = String::new();
    GRAPH.object(&mut output, object, 0)?;
    Ok(output)
}

impl Style {
    fn value(self, output: &mut String, value: &Value, depth: usize) -> Result<(), Error> {
        if depth > 200 {
            return Err(Error::Depth);
        }
        match value {
            Value::Null => output.push_str("null"),
            Value::Bool(true) => output.push_str("true"),
            Value::Bool(false) => output.push_str("false"),
            Value::Number(value) => write_number(output, value)?,
            Value::String(value) => write_string(output, value, self.ascii)?,
            Value::Array(values) => {
                output.push('[');
                for (index, value) in values.iter().enumerate() {
                    self.prefix(output, index, depth + 1)?;
                    self.value(output, value, depth + 1)?;
                }
                if !values.is_empty() {
                    self.line(output, depth)?;
                }
                output.push(']');
            }
            Value::Object(object) => self.object(output, object, depth)?,
        }
        Ok(())
    }

    fn object(
        self,
        output: &mut String,
        object: &Map<String, Value>,
        depth: usize,
    ) -> Result<(), Error> {
        output.push('{');
        let mut entries: Vec<_> = object.iter().collect();
        if self.sorted {
            entries.sort_unstable_by_key(|(key, _)| *key);
        }
        for (index, (key, value)) in entries.into_iter().enumerate() {
            self.prefix(output, index, depth + 1)?;
            write_string(output, key, self.ascii)?;
            output.push_str(if self.compact { ":" } else { ": " });
            self.value(output, value, depth + 1)?;
        }
        if !object.is_empty() {
            self.line(output, depth)?;
        }
        output.push('}');
        Ok(())
    }

    fn prefix(self, output: &mut String, index: usize, depth: usize) -> Result<(), Error> {
        if index > 0 {
            output.push_str(if self.compact || self.indent.is_some() {
                ","
            } else {
                ", "
            });
        }
        self.line(output, depth)
    }

    fn line(self, output: &mut String, depth: usize) -> Result<(), Error> {
        if let Some(indent) = self.indent {
            if indent > 16 {
                return Err(Error::Depth);
            }
            output.push('\n');
            output.extend(std::iter::repeat_n(' ', depth * indent));
        }
        Ok(())
    }
}

fn write_string(output: &mut String, value: &str, ascii: bool) -> Result<(), Error> {
    output.push('"');
    for character in value.chars() {
        match character {
            '"' => output.push_str("\\\""),
            '\\' => output.push_str("\\\\"),
            '\n' => output.push_str("\\n"),
            '\r' => output.push_str("\\r"),
            '\t' => output.push_str("\\t"),
            '\u{08}' => output.push_str("\\b"),
            '\u{0c}' => output.push_str("\\f"),
            ' '..='~' => output.push(character),
            c if c >= ' ' && !ascii => output.push(c),
            _ => {
                for unit in character.encode_utf16(&mut [0; 2]) {
                    write!(output, "\\u{unit:04x}")?;
                }
            }
        }
    }
    output.push('"');
    Ok(())
}

fn write_number(output: &mut String, value: &Number) -> Result<(), Error> {
    let token = value.as_str();
    if !token.contains(['.', 'e', 'E']) {
        output.push_str(if token == "-0" { "0" } else { token });
        return Ok(());
    }

    let shortest = value
        .as_f64()
        .and_then(Number::from_f64)
        .ok_or(Error::JsonNumber)?;
    let token = shortest.as_str();
    if let Some((mantissa, exponent)) = token.split_once('e') {
        let exponent: i32 = exponent.parse().map_err(|_| Error::JsonNumber)?;
        write!(output, "{mantissa}e{exponent:+03}")?;
    } else {
        let magnitude = token.strip_prefix('-').unwrap_or(token);
        let exponent_minus_five = magnitude
            .strip_prefix("0.0000")
            .filter(|digits| !digits.is_empty() && !digits.starts_with('0'));
        if let Some(digits) = exponent_minus_five {
            if token.starts_with('-') {
                output.push('-');
            }
            let (first, rest) = digits.split_at(1);
            output.push_str(first);
            if !rest.is_empty() {
                output.push('.');
                output.push_str(rest);
            }
            output.push_str("e-05");
        } else {
            output.push_str(token);
        }
    }
    Ok(())
}
