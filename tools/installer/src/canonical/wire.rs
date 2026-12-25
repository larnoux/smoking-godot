use super::{CanonicalError, MAX_DEPTH, PointerSegment, validate};
use serde::de::DeserializeOwned;
use serde_json::{Map, Value};

pub fn parse(input: &[u8]) -> Result<Value, CanonicalError> {
    let value = parse_document(input)?;
    validate(&value, &mut Vec::new())?;
    Ok(value)
}

pub fn parse_document(input: &[u8]) -> Result<Value, CanonicalError> {
    let mut reader = Reader(input);
    let value = reader.value(0)?;
    if reader.peek().is_some() {
        return Err(invalid_json());
    }
    Ok(value)
}

fn invalid_json() -> CanonicalError {
    CanonicalError::at("invalid_json", &[])
}

struct Reader<'a>(&'a [u8]);

impl Reader<'_> {
    fn peek(&mut self) -> Option<u8> {
        while let [b' ' | b'\n' | b'\t' | b'\r', tail @ ..] = self.0 {
            self.0 = tail;
        }
        self.0.first().copied()
    }

    fn eat(&mut self, token: u8) -> bool {
        if self.peek() == Some(token) {
            self.0 = &self.0[1..];
            return true;
        }
        false
    }

    fn scalar<T: DeserializeOwned>(&mut self) -> Result<T, CanonicalError> {
        let mut values = serde_json::Deserializer::from_slice(self.0).into_iter::<T>();
        let value = values.next().ok_or_else(invalid_json)?.map_err(|error| {
            if error.to_string().contains("surrogate")
                || error.to_string().contains("end of hex escape")
            {
                CanonicalError::at("lone_surrogate", &[])
            } else {
                invalid_json()
            }
        })?;
        self.0 = &self.0[values.byte_offset()..];
        Ok(value)
    }

    fn child(
        &mut self,
        depth: usize,
        segment: PointerSegment<'_>,
    ) -> Result<Value, CanonicalError> {
        self.value(depth + 1).map_err(|error| {
            let mut located = CanonicalError::at(error.reason, &[segment]);
            located.path.push_str(&error.path);
            located
        })
    }

    fn value(&mut self, depth: usize) -> Result<Value, CanonicalError> {
        match self.peek() {
            Some(b'{' | b'[') if depth >= MAX_DEPTH => Err(CanonicalError::at("too_deep", &[])),
            Some(b'{') => self.object(depth),
            Some(b'[') => self.array(depth),
            Some(b'"' | b'-' | b'0'..=b'9' | b't' | b'f' | b'n') => self.scalar(),
            _ => Err(invalid_json()),
        }
    }

    fn object(&mut self, depth: usize) -> Result<Value, CanonicalError> {
        self.0 = &self.0[1..];
        let mut entries = Map::new();
        if !self.eat(b'}') {
            loop {
                if self.peek() != Some(b'"') {
                    return Err(invalid_json());
                }
                let key: String = self.scalar()?;
                if !self.eat(b':') {
                    return Err(invalid_json());
                }
                let segment = PointerSegment::Key(&key);
                let value = self.child(depth, segment)?;
                entries.insert(key, value);
                if self.eat(b'}') {
                    break;
                }
                if !self.eat(b',') {
                    return Err(invalid_json());
                }
            }
        }
        Ok(Value::Object(entries))
    }

    fn array(&mut self, depth: usize) -> Result<Value, CanonicalError> {
        self.0 = &self.0[1..];
        let mut items = Vec::new();
        if !self.eat(b']') {
            loop {
                items.push(self.child(depth, PointerSegment::Index(items.len()))?);
                if self.eat(b']') {
                    break;
                }
                if !self.eat(b',') {
                    return Err(invalid_json());
                }
            }
        }
        Ok(Value::Array(items))
    }
}
