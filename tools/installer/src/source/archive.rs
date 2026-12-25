use std::cmp::Reverse;
use std::io::{self, Read, Seek, SeekFrom};

use flate2::{Decompress, FlushDecompress, Status};

use super::CHUNK;

const EOCD: &[u8; 4] = b"PK\x05\x06";
const EOCD64: &[u8; 4] = b"PK\x06\x06";
const LOCATOR64: &[u8; 4] = b"PK\x06\x07";
const CENTRAL: &[u8; 4] = b"PK\x01\x02";
const LOCAL: &[u8; 4] = b"PK\x03\x04";
const MAX_END_SIZE: u64 = 22 + 65_535;
const MAX_DIRECTORY_BYTES: u64 = 32 * 1024 * 1024;
const MAX_DIRECTORY_ROWS: usize = 65_536;
const FLAG_UTF8: u16 = 1 << 11;
const FLAG_ENCRYPTED: u16 = 1;
const FLAG_PATCHED: u16 = 1 << 5;
const FLAG_STRONG_ENCRYPTION: u16 = 1 << 6;

#[derive(Clone, Debug)]
pub(super) struct Member {
    pub(super) original_name: String,
    pub(super) flags: u16,
    pub(super) method: u16,
    pub(super) crc32: u32,
    pub(super) size: u64,
    pub(super) compressed_size: u64,
    pub(super) offset: u64,
    attributes: u32,
    unicode_name: Option<String>,
}

impl Member {
    pub(super) fn filename(&self) -> &str {
        let name = self.unicode_name.as_deref().unwrap_or(&self.original_name);
        name.split_once('\0').map_or(name, |(head, _)| head)
    }

    pub(super) fn is_dir(&self) -> bool {
        self.filename().ends_with(['/', '\\'])
    }

    pub(super) fn is_link(&self) -> bool {
        self.attributes >> 16 & 0o170_000 == 0o120_000
    }

    pub(super) fn encrypted(&self) -> bool {
        self.flags & FLAG_ENCRYPTED != 0
    }
}

#[derive(Clone, Copy)]
pub(super) struct Directory {
    pub(super) start: u64,
    end: u64,
    prefix: u64,
}

impl Directory {
    pub(super) fn locate(reader: &mut (impl Read + Seek)) -> io::Result<Self> {
        let file_size = reader.seek(SeekFrom::End(0))?;
        let tail_start = file_size.saturating_sub(MAX_END_SIZE);
        let tail_size = usize::try_from(file_size - tail_start).map_err(io::Error::other)?;
        reader.seek(SeekFrom::Start(tail_start))?;
        let mut tail = vec![0; tail_size];
        reader.read_exact(&mut tail)?;
        let direct = tail
            .len()
            .checked_sub(22)
            .filter(|&start| tail[start..].starts_with(EOCD) && tail[tail.len() - 2..] == [0, 0]);
        let end_position = direct
            .or_else(|| tail.windows(4).rposition(|window| window == EOCD))
            .ok_or_else(|| bad("missing ZIP end record"))?;
        let end = tail
            .get(end_position..)
            .and_then(<[u8]>::first_chunk::<22>)
            .ok_or_else(|| bad("truncated ZIP end record"))?;
        let end_position = tail_start + end_position as u64;
        let mut end_offset = end_position;
        let mut central_size = u64::from(word(end, 12));
        let mut central_offset = u64::from(word(end, 16));
        if let Some(zip64) = zip64_end(reader, end_position)? {
            end_offset = zip64.position;
            central_size = zip64.size;
            central_offset = zip64.offset;
        } else if end_offset < central_size || half(end, 4) != 0 || half(end, 6) != 0 {
            return Err(bad("invalid central directory bounds or split archive"));
        }
        if central_size > MAX_DIRECTORY_BYTES {
            return Err(bad("central ZIP directory exceeds the metadata budget"));
        }
        let start = end_offset
            .checked_sub(central_size)
            .ok_or_else(|| bad("central directory exceeds file bounds"))?;
        let prefix = start
            .checked_sub(central_offset)
            .ok_or_else(|| bad("invalid central directory offset"))?;
        Ok(Self {
            start,
            end: end_offset,
            prefix,
        })
    }

    pub(super) fn rows<R: Read + Seek>(self, reader: &mut R) -> io::Result<Rows<'_, R>> {
        reader.seek(SeekFrom::Start(self.start))?;
        Ok(Rows {
            reader,
            remaining: self.end - self.start,
            prefix: self.prefix,
            consumed: 0,
        })
    }

    pub(super) fn member_ends(self, offsets: &[u64]) -> Vec<u64> {
        let mut order: Vec<_> = (0..offsets.len()).collect();
        order.sort_unstable_by_key(|&index| (Reverse(offsets[index]), Reverse(index)));
        let mut limits = vec![self.start; offsets.len()];
        let mut end = self.start;
        for index in order {
            limits[index] = end.min(self.start);
            end = offsets[index];
        }
        limits
    }
}

struct Directory64 {
    position: u64,
    size: u64,
    offset: u64,
}

fn zip64_end(reader: &mut (impl Read + Seek), eocd: u64) -> io::Result<Option<Directory64>> {
    let Some(locator_offset) = eocd.checked_sub(20) else {
        return Ok(None);
    };
    reader.seek(SeekFrom::Start(locator_offset))?;
    let locator = record::<20>(reader)?;
    if &locator[..4] != LOCATOR64 {
        return Ok(None);
    }
    if word(&locator, 4) != 0 || word(&locator, 16) != 1 {
        return Err(bad("split ZIP64 archive"));
    }
    let declared = wide(&locator, 8);
    let fixed = locator_offset
        .checked_sub(56)
        .ok_or_else(|| bad("truncated ZIP64 end record"))?;
    let offsets = [declared, fixed];
    for position in offsets {
        if position > fixed {
            continue;
        }
        reader.seek(SeekFrom::Start(position))?;
        let end = record::<56>(reader)?;
        if &end[..4] == EOCD64 && wide(&end, 4).checked_add(12) == Some(locator_offset - position) {
            if word(&end, 16) != 0 || word(&end, 20) != 0 {
                return Err(bad("split ZIP64 archive"));
            }
            let size = wide(&end, 40);
            let offset = wide(&end, 48);
            if offset.checked_add(size) != Some(declared) {
                return Err(bad("invalid ZIP64 central directory offset"));
            }
            return Ok(Some(Directory64 {
                position,
                size,
                offset,
            }));
        }
    }
    Err(bad("invalid ZIP64 end record"))
}

pub(super) struct Rows<'a, R> {
    reader: &'a mut R,
    remaining: u64,
    prefix: u64,
    consumed: usize,
}

impl<R: Read + Seek> Rows<'_, R> {
    pub(super) fn next(&mut self) -> io::Result<Option<Member>> {
        if self.remaining == 0 {
            return Ok(None);
        }
        if self.consumed >= MAX_DIRECTORY_ROWS {
            return Err(bad("central ZIP directory exceeds the row budget"));
        }
        self.consumed += 1;
        self.consume(46)?;
        let data = record::<46>(self.reader)?;
        if &data[..4] != CENTRAL || data[6] > 63 {
            return Err(bad("invalid or unsupported central ZIP header"));
        }
        let name_len = usize::from(half(&data, 28));
        let extra_len = usize::from(half(&data, 30));
        let comment_len = u64::from(half(&data, 32));
        self.consume((name_len + extra_len) as u64 + comment_len)?;
        let mut name = vec![0; name_len];
        self.reader.read_exact(&mut name)?;
        let mut extra = vec![0; extra_len];
        self.reader.read_exact(&mut extra)?;
        if comment_len != 0 {
            self.reader
                .seek(SeekFrom::Current(i64::from(half(&data, 32))))?;
        }
        let flags = half(&data, 8);
        let mut size = u64::from(word(&data, 24));
        let mut compressed_size = u64::from(word(&data, 20));
        let mut offset = u64::from(word(&data, 42));
        let unicode_name = decode_extra(
            &extra,
            [&mut size, &mut compressed_size, &mut offset],
            &name,
        )?;
        let offset = self
            .prefix
            .checked_add(offset)
            .ok_or_else(|| bad("invalid ZIP member offset"))?;
        Ok(Some(Member {
            original_name: decode_name(&name, flags)?,
            flags,
            method: half(&data, 10),
            crc32: word(&data, 16),
            size,
            compressed_size,
            offset,
            attributes: word(&data, 38),
            unicode_name,
        }))
    }

    fn consume(&mut self, amount: u64) -> io::Result<()> {
        self.remaining = self
            .remaining
            .checked_sub(amount)
            .ok_or_else(|| bad("truncated central ZIP directory"))?;
        Ok(())
    }
}

fn decode_extra(
    mut data: &[u8],
    mut fields: [&mut u64; 3],
    raw_name: &[u8],
) -> io::Result<Option<String>> {
    let mut unicode_name = None;
    while let Some(header) = data.first_chunk::<4>() {
        let length = usize::from(half(header, 2));
        let (payload, rest) = data[4..]
            .split_at_checked(length)
            .ok_or_else(|| bad("invalid ZIP extra-field size"))?;
        match half(header, 0) {
            1 => decode_member_sizes(payload, &mut fields)?,
            0x7075 => {
                let (prefix, text) = payload
                    .split_first_chunk::<5>()
                    .ok_or_else(|| bad("truncated ZIP Unicode path extra field"))?;
                if prefix[0] == 1
                    && word(prefix, 1) == crc32fast::hash(raw_name)
                    && !text.is_empty()
                {
                    unicode_name =
                        Some(String::from_utf8(text.to_vec()).map_err(io::Error::other)?);
                }
            }
            _ => {}
        }
        data = rest;
    }
    Ok(unicode_name)
}

fn decode_member_sizes(mut values: &[u8], fields: &mut [&mut u64; 3]) -> io::Result<()> {
    for (index, target) in fields.iter_mut().enumerate() {
        if **target == u64::from(u32::MAX) || (index == 0 && **target == u64::MAX) {
            let (encoded, next) = values
                .split_first_chunk::<8>()
                .ok_or_else(|| bad("missing ZIP64 member size or offset"))?;
            **target = u64::from_le_bytes(*encoded);
            values = next;
        }
    }
    Ok(())
}

pub(super) enum TransferError {
    Archive(io::Error),
    Sink(io::Error),
}

pub(super) fn transfer<R: Read + Seek>(
    reader: &mut R,
    member: &Member,
    next_offset: u64,
    write: impl FnMut(&[u8]) -> io::Result<()>,
) -> Result<(), TransferError> {
    let data = locate_member(reader, member, next_offset).map_err(TransferError::Archive)?;
    let mut proof = Transfer {
        size: 0,
        crc: crc32fast::Hasher::new(),
        member,
        write,
    };
    match member.method {
        0 => copy_stored(data, &mut proof)?,
        8 => inflate(data, &mut proof)?,
        _ => return Err(TransferError::Archive(bad("unsupported ZIP compression"))),
    }
    if proof.size == member.size && proof.crc.finalize() == member.crc32 {
        Ok(())
    } else {
        Err(TransferError::Archive(bad(
            "ZIP member size or CRC-32 mismatch",
        )))
    }
}

fn locate_member<'a, R: Read + Seek>(
    reader: &'a mut R,
    member: &Member,
    next_offset: u64,
) -> io::Result<io::Take<&'a mut R>> {
    if member
        .offset
        .checked_add(30)
        .is_none_or(|end| end > next_offset)
    {
        return Err(bad("local ZIP header exceeds member bounds"));
    }
    reader.seek(SeekFrom::Start(member.offset))?;
    let header = record::<30>(reader)?;
    let local_flags = half(&header, 6);
    if &header[..4] != LOCAL
        || member.flags & (FLAG_ENCRYPTED | FLAG_PATCHED | FLAG_STRONG_ENCRYPTION) != 0
    {
        return Err(bad("invalid or unsupported local ZIP header"));
    }
    let name_len = u64::from(half(&header, 26));
    let extra_len = u64::from(half(&header, 28));
    let data_offset = member
        .offset
        .checked_add(30 + name_len + extra_len)
        .ok_or_else(|| bad("invalid ZIP member data offset"))?;
    if data_offset
        .checked_add(member.compressed_size)
        .is_none_or(|end| end > next_offset)
    {
        return Err(bad("compressed ZIP member exceeds member bounds"));
    }
    let mut name = vec![0; usize::from(half(&header, 26))];
    reader.read_exact(&mut name)?;
    if decode_name(&name, local_flags)? != member.original_name {
        return Err(bad("local and central ZIP member names differ"));
    }
    reader.seek(SeekFrom::Start(data_offset))?;
    Ok(reader.take(member.compressed_size))
}

struct Transfer<'a, F> {
    size: u64,
    crc: crc32fast::Hasher,
    member: &'a Member,
    write: F,
}

impl<F: FnMut(&[u8]) -> io::Result<()>> Transfer<'_, F> {
    fn block(&mut self, data: &[u8]) -> Result<(), TransferError> {
        self.size = self
            .size
            .checked_add(data.len() as u64)
            .filter(|&size| size <= self.member.size)
            .ok_or_else(|| {
                TransferError::Archive(bad("ZIP member expanded beyond its declared size"))
            })?;
        self.crc.update(data);
        (self.write)(data).map_err(TransferError::Sink)
    }
}

fn copy_stored(
    mut data: impl Read,
    proof: &mut Transfer<'_, impl FnMut(&[u8]) -> io::Result<()>>,
) -> Result<(), TransferError> {
    let mut buffer = vec![0; buffer_size(proof.member.compressed_size)];
    loop {
        let got = read_block(&mut data, &mut buffer).map_err(TransferError::Archive)?;
        if got == 0 {
            return Ok(());
        }
        proof.block(&buffer[..got])?;
    }
}

fn inflate(
    mut data: impl Read,
    proof: &mut Transfer<'_, impl FnMut(&[u8]) -> io::Result<()>>,
) -> Result<(), TransferError> {
    let mut decoder = Decompress::new(false);
    let mut input = vec![0; buffer_size(proof.member.compressed_size)];
    let mut output = vec![0; buffer_size(proof.member.size.saturating_add(1))];
    let (mut start, mut end) = (0, 0);
    loop {
        if start == end {
            end = read_block(&mut data, &mut input).map_err(TransferError::Archive)?;
            start = 0;
        }
        let before_in = decoder.total_in();
        let before_out = decoder.total_out();
        let flush = if start == end {
            FlushDecompress::Finish
        } else {
            FlushDecompress::None
        };
        let state = decoder
            .decompress(&input[start..end], &mut output, flush)
            .map_err(|error| TransferError::Archive(io::Error::other(error)))?;
        let used = usize::try_from(decoder.total_in() - before_in)
            .map_err(|error| TransferError::Archive(io::Error::other(error)))?;
        let made = usize::try_from(decoder.total_out() - before_out)
            .map_err(|error| TransferError::Archive(io::Error::other(error)))?;
        start += used;
        if made != 0 {
            proof.block(&output[..made])?;
        }
        if state == Status::StreamEnd {
            return Ok(());
        }
        if used == 0 && made == 0 {
            return Err(TransferError::Archive(bad(
                "truncated or invalid deflate stream",
            )));
        }
    }
}

fn buffer_size(declared: u64) -> usize {
    usize::try_from(declared).unwrap_or(CHUNK).clamp(1, CHUNK)
}

pub(super) fn read_block(reader: &mut impl Read, buffer: &mut [u8]) -> io::Result<usize> {
    loop {
        match reader.read(buffer) {
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            result => return result,
        }
    }
}

fn record<const N: usize>(reader: &mut impl Read) -> io::Result<[u8; N]> {
    let mut bytes = [0; N];
    reader.read_exact(&mut bytes)?;
    Ok(bytes)
}

fn half(bytes: &[u8], offset: usize) -> u16 {
    u16::from_le_bytes(std::array::from_fn(|index| bytes[offset + index]))
}

fn word(bytes: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes(std::array::from_fn(|index| bytes[offset + index]))
}

fn wide(bytes: &[u8], offset: usize) -> u64 {
    u64::from_le_bytes(std::array::from_fn(|index| bytes[offset + index]))
}

fn bad(message: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

fn decode_name(bytes: &[u8], flags: u16) -> io::Result<String> {
    const CP437: [char; 128] = [
        'Ç', 'ü', 'é', 'â', 'ä', 'à', 'å', 'ç', 'ê', 'ë', 'è', 'ï', 'î', 'ì', 'Ä', 'Å', 'É', 'æ',
        'Æ', 'ô', 'ö', 'ò', 'û', 'ù', 'ÿ', 'Ö', 'Ü', '¢', '£', '¥', '₧', 'ƒ', 'á', 'í', 'ó', 'ú',
        'ñ', 'Ñ', 'ª', 'º', '¿', '⌐', '¬', '½', '¼', '¡', '«', '»', '░', '▒', '▓', '│', '┤', '╡',
        '╢', '╖', '╕', '╣', '║', '╗', '╝', '╜', '╛', '┐', '└', '┴', '┬', '├', '─', '┼', '╞', '╟',
        '╚', '╔', '╩', '╦', '╠', '═', '╬', '╧', '╨', '╤', '╥', '╙', '╘', '╒', '╓', '╫', '╪', '┘',
        '┌', '█', '▄', '▌', '▐', '▀', 'α', 'ß', 'Γ', 'π', 'Σ', 'σ', 'µ', 'τ', 'Φ', 'Θ', 'Ω', 'δ',
        '∞', 'φ', 'ε', '∩', '≡', '±', '≥', '≤', '⌠', '⌡', '÷', '≈', '°', '∙', '·', '√', 'ⁿ', '²',
        '■', '\u{a0}',
    ];
    if flags & FLAG_UTF8 != 0 {
        return String::from_utf8(bytes.to_vec()).map_err(io::Error::other);
    }
    Ok(bytes
        .iter()
        .map(|&byte| {
            if byte < 128 {
                char::from(byte)
            } else {
                CP437[usize::from(byte) - 128]
            }
        })
        .collect())
}
