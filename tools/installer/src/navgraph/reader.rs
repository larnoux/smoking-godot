use super::{Error, VERSION};
use serde::de::DeserializeOwned;

pub(super) struct Reader<'a> {
    bytes: &'a [u8],
}

impl<'a> Reader<'a> {
    pub(super) fn new(bytes: &'a [u8]) -> Self {
        Self { bytes }
    }

    pub(super) fn take(&mut self, length: usize) -> Result<&'a [u8], Error> {
        let (block, rest) = self
            .bytes
            .split_at_checked(length)
            .ok_or(Error::Truncated)?;
        self.bytes = rest;
        Ok(block)
    }

    pub(super) fn is_empty(&self) -> bool {
        self.bytes.is_empty()
    }

    pub(super) fn tag(&mut self, tag: [u8; 4]) -> bool {
        if let Some(rest) = self.bytes.strip_prefix(tag.as_slice()) {
            self.bytes = rest;
            true
        } else {
            false
        }
    }

    pub(super) fn version(&mut self, section: &'static str) -> Result<(), Error> {
        let version = u32::from_le_bytes(self.word()?);
        if version != VERSION {
            return Err(Error::Version { section, version });
        }
        Ok(())
    }

    pub(super) fn length(&mut self) -> Result<usize, Error> {
        usize::try_from(u32::from_le_bytes(self.word()?)).map_err(|_| Error::Size)
    }

    pub(super) fn json<T: DeserializeOwned>(&mut self) -> Result<T, Error> {
        let length = self.length()?;
        Ok(serde_json::from_slice(self.take(length)?)?)
    }

    pub(super) fn rows<T>(
        &mut self,
        count: usize,
        row_size: usize,
        mut read_record: impl FnMut(&mut Self) -> Result<T, Error>,
    ) -> Result<Vec<T>, Error> {
        let bytes = self.take(count.checked_mul(row_size).ok_or(Error::Size)?)?;
        let mut reader = Self::new(bytes);
        let mut result = Vec::with_capacity(count);
        for _ in 0..count {
            result.push(read_record(&mut reader)?);
        }
        if !reader.is_empty() {
            return Err(Error::Size);
        }
        Ok(result)
    }

    pub(super) fn float(&mut self) -> Result<f32, Error> {
        Ok(f32::from_le_bytes(self.word()?))
    }

    pub(super) fn float_row<const N: usize>(&mut self) -> Result<[f32; N], Error> {
        let mut row = [0.0; N];
        for value in &mut row {
            *value = self.float()?;
        }
        Ok(row)
    }

    pub(super) fn integer_row<const N: usize>(&mut self) -> Result<[i32; N], Error> {
        let mut row = [0; N];
        for value in &mut row {
            *value = i32::from_le_bytes(self.word()?);
        }
        Ok(row)
    }

    fn word(&mut self) -> Result<[u8; 4], Error> {
        let (word, rest) = self.bytes.split_first_chunk().ok_or(Error::Truncated)?;
        self.bytes = rest;
        Ok(*word)
    }
}
