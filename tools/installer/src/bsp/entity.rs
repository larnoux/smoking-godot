use std::borrow::Cow;
use std::collections::BTreeMap;

use super::{BrushModelEntity, Brushes, BspCollision, Entity, Error, MASK_ALL, Vec3};

impl BspCollision {
    pub fn brush_model_entities(
        &self,
        classnames: &[&str],
    ) -> Result<Vec<BrushModelEntity<'_>>, Error> {
        let wanted: Vec<_> = classnames.iter().map(|name| normalized(name)).collect();
        let mut found = Vec::new();
        for entity in &self.entities {
            let classname = normalized(&entity.classname);
            if !wanted.contains(&classname) {
                continue;
            }
            let Some(model_index) = entity
                .fields
                .get("model")
                .and_then(|model| model.strip_prefix('*'))
                .and_then(model_index)
            else {
                continue;
            };
            let Some(model) = self.models.get(model_index) else {
                continue;
            };
            let origin = entity_origin(entity)?;
            found.push(BrushModelEntity {
                entity_index: entity.index,
                classname,
                model: model_index,
                origin,
                mins: std::array::from_fn(|axis| model.mins[axis] + origin[axis]),
                maxs: std::array::from_fn(|axis| model.maxs[axis] + origin[axis]),
                fields: &entity.fields,
            });
        }
        Ok(found)
    }

    #[must_use]
    pub fn box_touches_entity(
        &self,
        entity: &BrushModelEntity<'_>,
        point: Vec3,
        mins: Vec3,
        maxs: Vec3,
    ) -> bool {
        let Some(model) = self.models.get(entity.model) else {
            return false;
        };
        let local: Vec3 = std::array::from_fn(|axis| point[axis] - entity.origin[axis]);
        if (0..3).any(|axis| {
            local[axis] + maxs[axis] < model.mins[axis]
                || local[axis] + mins[axis] > model.maxs[axis]
        }) {
            return false;
        }
        let brushes = Brushes::Range(model.first_brush..model.first_brush + model.brush_count);
        self.trace_box(local, local, mins, maxs, MASK_ALL, brushes)
            .start_solid
    }
}

pub(super) fn parse(raw: &[u8]) -> Result<Vec<Entity>, Error> {
    let end = raw
        .iter()
        .rposition(|&byte| byte != 0)
        .map_or(0, |index| index + 1);
    let tokens = tokenize(&raw[..end])?;
    let mut entities = Vec::new();
    let mut tokens = tokens.into_iter();
    while let Some(token) = tokens.next() {
        if token != b"{" {
            return Err(syntax("entity must begin with {"));
        }
        let mut fields = BTreeMap::new();
        let mut pairs = Vec::new();
        loop {
            let key = tokens.next().ok_or_else(|| syntax("unterminated entity"))?;
            if key == b"}" {
                break;
            }
            let value = tokens
                .next()
                .filter(|&value| value != b"{" && value != b"}")
                .ok_or_else(|| syntax("entity has incomplete key/value pair"))?;
            if key == b"{" {
                return Err(syntax("entity key is a brace"));
            }
            let key: String = key.iter().copied().map(char::from).collect();
            let value: String = value.iter().copied().map(char::from).collect();
            fields.insert(key.clone(), value.clone());
            pairs.push([key, value]);
        }
        entities.push(Entity {
            index: entities.len(),
            classname: fields.get("classname").cloned().unwrap_or_default(),
            fields,
            pairs,
        });
    }
    Ok(entities)
}

fn tokenize(text: &[u8]) -> Result<Vec<&[u8]>, Error> {
    let mut tokens = Vec::new();
    let mut cursor = 0;
    while let Some(&byte) = text.get(cursor) {
        if python_whitespace(char::from(byte)) {
            cursor += 1;
            continue;
        }
        let rest = &text[cursor..];
        match rest {
            [b'/', b'/', tail @ ..] => {
                cursor += tail
                    .iter()
                    .position(|&byte| byte == b'\n')
                    .map_or(rest.len(), |end| end + 3);
            }
            [b'/', b'*', tail @ ..] => {
                let end = tail
                    .windows(2)
                    .position(|pair| pair == b"*/")
                    .ok_or_else(|| syntax("unterminated entity block comment"))?;
                cursor += end + 4;
            }
            [b'{' | b'}', ..] => {
                tokens.push(&rest[..1]);
                cursor += 1;
            }
            [b'"', tail @ ..] => {
                let end = tail
                    .iter()
                    .position(|&byte| byte == b'"')
                    .ok_or_else(|| syntax("unterminated quoted entity value"))?;
                tokens.push(&tail[..end]);
                cursor += end + 2;
            }
            _ => {
                return Err(Error::EntitySyntax(format!(
                    "unexpected entity character at offset {cursor}"
                )));
            }
        }
    }
    Ok(tokens)
}

fn syntax(message: &str) -> Error {
    Error::EntitySyntax(message.to_owned())
}

fn python_whitespace(character: char) -> bool {
    character.is_whitespace() || matches!(character, '\u{1c}'..='\u{1f}')
}

fn normalized(value: &str) -> String {
    value.trim_matches(python_whitespace).to_lowercase()
}

fn model_index(value: &str) -> Option<usize> {
    let value = value.trim_matches(python_whitespace);
    let number = decimal_token(value)?.parse::<i64>().ok()?;
    usize::try_from(number).ok()
}

fn entity_origin(entity: &Entity) -> Result<Vec3, Error> {
    let Some(value) = entity.fields.get("origin") else {
        return Ok([0.0; 3]);
    };
    let mut coordinates = value
        .split(python_whitespace)
        .filter(|part| !part.is_empty());
    let (Some(x), Some(y), Some(z), None) = (
        coordinates.next(),
        coordinates.next(),
        coordinates.next(),
        coordinates.next(),
    ) else {
        return Ok([0.0; 3]);
    };
    let mut origin = [0.0; 3];
    for (target, token) in origin.iter_mut().zip([x, y, z]) {
        *target = decimal_token(token)
            .and_then(|number| number.parse::<f64>().ok())
            .filter(|number| number.is_finite())
            .ok_or(Error::EntityOrigin(entity.index))?;
    }
    Ok(origin)
}

fn decimal_token(value: &str) -> Option<Cow<'_, str>> {
    if !value.contains('_') {
        return Some(Cow::Borrowed(value));
    }
    let bytes = value.as_bytes();
    for (index, &byte) in bytes.iter().enumerate() {
        if byte == b'_'
            && (index == 0
                || !bytes[index - 1].is_ascii_digit()
                || !bytes.get(index + 1).is_some_and(u8::is_ascii_digit))
        {
            return None;
        }
    }
    Some(Cow::Owned(value.replace('_', "")))
}
