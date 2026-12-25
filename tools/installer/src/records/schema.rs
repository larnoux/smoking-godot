use std::sync::LazyLock;

use serde::{Deserialize, Deserializer};
use serde_json::{Map, Number, Value};

use super::{RecordError, is_asset_id, is_node_ref, is_path_segment, is_rel_path, pointer};

static SCHEMAS: LazyLock<Result<[Schema; 5], serde_json::Error>> = LazyLock::new(|| {
    Ok([
        serde_json::from_str(include_str!(
            "../../../content_importer/contracts/schemas/source_profile.v1.json"
        ))?,
        serde_json::from_str(include_str!(
            "../../../content_importer/contracts/schemas/source_snapshot.v1.json"
        ))?,
        serde_json::from_str(include_str!(
            "../../../content_importer/contracts/schemas/artifact.v1.json"
        ))?,
        serde_json::from_str(include_str!(
            "../../../content_importer/contracts/schemas/registration.v1.json"
        ))?,
        serde_json::from_str(include_str!(
            "../../../content_importer/contracts/schemas/selection.v1.json"
        ))?,
    ])
});

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Schema {
    #[serde(rename = "type")]
    types: Option<Types>,
    #[serde(default, rename = "const", deserialize_with = "constant")]
    constant: Option<Value>,
    #[serde(rename = "enum")]
    options: Option<Vec<Value>>,
    pattern: Option<Pattern>,
    format: Option<Format>,
    minimum: Option<i64>,
    maximum: Option<i64>,
    #[serde(rename = "minItems")]
    min_items: Option<usize>,
    items: Option<Box<Schema>>,
    #[serde(default)]
    required: Vec<String>,
    #[serde(default, deserialize_with = "properties")]
    properties: Vec<(String, Schema)>,
    #[serde(rename = "additionalProperties")]
    extras: Option<Extras>,
    #[serde(rename = "description")]
    _description: Option<Value>,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Types {
    Single(Type),
    Union(Vec<Type>),
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Type {
    Object,
    Array,
    String,
    Integer,
    Boolean,
    Null,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Extras {
    Flag(bool),
    Shape(Box<Schema>),
}

#[derive(Clone, Copy, Deserialize)]
enum Pattern {
    #[serde(rename = "^[0-9a-f]{64}$")]
    Hex,
    #[serde(rename = "^[a-z][a-z0-9_.]*/[0-9]+$")]
    Schema,
    #[serde(rename = "^[a-z][a-z0-9_]*$")]
    Name,
    #[serde(rename = "^[a-z0-9][a-z0-9_.-]*/[a-z0-9][a-z0-9_.-]*$")]
    Node,
    #[serde(rename = "^[a-z0-9][a-z0-9_.-]*$")]
    Identifier,
    #[serde(rename = "^files/.+$")]
    Files,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Format {
    RelPath,
    AssetId,
    Segment,
    NodeRef,
}

pub(super) fn walk(index: usize, document: &Value) -> Result<(), RecordError> {
    let schemas = SCHEMAS
        .as_ref()
        .map_err(|_| RecordError::new("schema_definition_invalid", ""))?;
    schemas
        .get(index)
        .ok_or_else(|| RecordError::new("unsupported_schema", ""))?
        .walk(document, "")
}

fn properties<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> Result<Vec<(String, Schema)>, D::Error> {
    let raw = Map::<String, Value>::deserialize(deserializer)?;
    raw.into_iter()
        .map(|(name, value)| {
            serde_json::from_value(value)
                .map(|schema| (name, schema))
                .map_err(serde::de::Error::custom)
        })
        .collect()
}

fn constant<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Option<Value>, D::Error> {
    Value::deserialize(deserializer).map(Some)
}

impl Schema {
    fn walk(&self, value: &Value, path: &str) -> Result<(), RecordError> {
        if self
            .types
            .as_ref()
            .is_some_and(|types| !types.accept(value))
        {
            return Err(RecordError::new("wrong_type", path));
        }
        if self
            .constant
            .as_ref()
            .is_some_and(|constant| constant != value)
            || self
                .options
                .as_ref()
                .is_some_and(|options| !options.contains(value))
        {
            return Err(RecordError::new("out_of_range", path));
        }
        match value {
            Value::String(text) => self.string(text, path),
            Value::Number(number) if is_integer(number) => self.integer(number, path),
            Value::Array(items) => self.array(items, path),
            Value::Object(object) => self.object(object, path),
            _ => Ok(()),
        }
    }

    fn string(&self, text: &str, path: &str) -> Result<(), RecordError> {
        if self.pattern.is_some_and(|pattern| !pattern.matches(text))
            || self.format.is_some_and(|format| !format.matches(text))
        {
            return Err(RecordError::new("pattern_mismatch", path));
        }
        Ok(())
    }

    fn integer(&self, number: &Number, path: &str) -> Result<(), RecordError> {
        let text = number.as_str();
        let integer = text.parse::<i128>().unwrap_or_else(|_| {
            if text.starts_with('-') {
                i128::MIN
            } else {
                i128::MAX
            }
        });
        if self.minimum.is_some_and(|min| integer < i128::from(min))
            || self.maximum.is_some_and(|max| integer > i128::from(max))
        {
            return Err(RecordError::new("out_of_range", path));
        }
        Ok(())
    }

    fn array(&self, values: &[Value], path: &str) -> Result<(), RecordError> {
        if self.min_items.is_some_and(|min| values.len() < min) {
            return Err(RecordError::new("out_of_range", path));
        }
        if let Some(schema) = &self.items {
            for (index, item) in values.iter().enumerate() {
                schema.walk(item, &pointer(path, index))?;
            }
        }
        Ok(())
    }

    fn object(&self, values: &Map<String, Value>, path: &str) -> Result<(), RecordError> {
        for key in &self.required {
            if !values.contains_key(key) {
                return Err(RecordError::new("missing_field", &pointer(path, key)));
            }
        }
        if let Some(extras) = &self.extras {
            let mut remaining: Vec<_> = values
                .iter()
                .filter(|(key, _)| !self.properties.iter().any(|(name, _)| name == *key))
                .collect();
            remaining.sort_unstable_by_key(|(key, _)| *key);
            for (key, value) in remaining {
                match extras {
                    Extras::Flag(false) => {
                        return Err(RecordError::new("unknown_field", &pointer(path, key)));
                    }
                    Extras::Shape(shape) => shape.walk(value, &pointer(path, key))?,
                    Extras::Flag(true) => {}
                }
            }
        }
        for (key, schema) in &self.properties {
            if let Some(value) = values.get(key) {
                schema.walk(value, &pointer(path, key))?;
            }
        }
        Ok(())
    }
}

impl Types {
    fn accept(&self, value: &Value) -> bool {
        match self {
            Self::Single(kind) => kind.accept(value),
            Self::Union(kinds) => kinds.iter().any(|kind| kind.accept(value)),
        }
    }
}

impl Type {
    fn accept(self, value: &Value) -> bool {
        match self {
            Self::Object => value.is_object(),
            Self::Array => value.is_array(),
            Self::String => value.is_string(),
            Self::Integer => value.as_number().is_some_and(is_integer),
            Self::Boolean => value.is_boolean(),
            Self::Null => value.is_null(),
        }
    }
}

impl Pattern {
    fn matches(self, text: &str) -> bool {
        match self {
            Self::Hex => hex64(text),
            Self::Schema => text.split_once('/').is_some_and(|(name, version)| {
                prefix_and_tail(
                    name,
                    |byte| byte.is_ascii_lowercase(),
                    |byte| lower_or_digit(byte) || matches!(byte, b'_' | b'.'),
                ) && !version.is_empty()
                    && version.bytes().all(|byte| byte.is_ascii_digit())
            }),
            Self::Name => prefix_and_tail(
                text,
                |byte| byte.is_ascii_lowercase(),
                |byte| lower_or_digit(byte) || byte == b'_',
            ),
            Self::Node => text
                .split_once('/')
                .is_some_and(|(module, node)| identifier(module) && identifier(node)),
            Self::Identifier => identifier(text),
            Self::Files => text
                .strip_prefix("files/")
                .is_some_and(|name| !name.is_empty() && !name.contains('\n')),
        }
    }
}

impl Format {
    fn matches(self, text: &str) -> bool {
        match self {
            Self::RelPath => is_rel_path(text),
            Self::AssetId => is_asset_id(text),
            Self::Segment => is_path_segment(text),
            Self::NodeRef => is_node_ref(text),
        }
    }
}

fn is_integer(number: &Number) -> bool {
    !number.as_str().contains(['.', 'e', 'E'])
}

pub(super) fn hex64(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

pub(super) fn identifier(text: &str) -> bool {
    prefix_and_tail(text, lower_or_digit, |byte| {
        lower_or_digit(byte) || matches!(byte, b'_' | b'.' | b'-')
    })
}

fn lower_or_digit(byte: u8) -> bool {
    byte.is_ascii_lowercase() || byte.is_ascii_digit()
}

fn prefix_and_tail(
    text: &str,
    first: impl FnOnce(u8) -> bool,
    tail: impl FnMut(u8) -> bool,
) -> bool {
    let mut bytes = text.bytes();
    bytes.next().is_some_and(first) && bytes.all(tail)
}
