//! Compact binary encoding for world snapshots.
//!
//! A snapshot is an eight byte header, the magic `FSRW` then a little-endian
//! `u32` format version, followed by the payload. The payload is not
//! self-describing. Scalars are fixed-width little-endian. Sequences, maps,
//! strings and byte strings carry a `u64` length prefix, enum variants a
//! `u32` index and options a one byte tag. Tuples and structs are their
//! fields in declaration order.
//!
//! The payload follows the field order of the snapshotted types, which
//! belongs to the physics engine version this library links. Snapshots are
//! therefore not portable across releases of the native library. Bump
//! [`VERSION`] whenever the encoding or the snapshotted types change, so an
//! older snapshot is rejected instead of misread.
//!
//! Decoding untrusted bytes returns an error and never panics. A length
//! prefix larger than the remaining input is rejected before anything is
//! allocated, and nesting is capped at [`MAX_DEPTH`]. The length rule needs
//! every element to occupy at least one byte, so the encoder refuses a
//! sequence or map whose entries encode to nothing.

use serde::de::{
    self, Deserialize, DeserializeSeed, EnumAccess, IntoDeserializer, MapAccess, SeqAccess,
    VariantAccess, Visitor,
};
use serde::ser::{self, Serialize};
use std::fmt;

const MAGIC: [u8; 4] = *b"FSRW";

/// Format version written after the magic.
pub const VERSION: u32 = 1;

/// Deepest nesting of compound values the decoder follows. Real snapshots
/// stay far below it, and hostile input cannot recurse past it.
pub const MAX_DEPTH: u32 = 64;

/// Largest element count reported to a collection before it has decoded
/// anything, which bounds what it reserves up front.
const MAX_SIZE_HINT: usize = 4096;

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, PartialEq)]
pub enum Error {
    /// Raised by a type's own serialization code.
    Message(String),
    /// The input ended inside a value.
    UnexpectedEnd,
    /// The input does not start with the snapshot magic.
    BadMagic,
    /// The header names a format version this library does not read.
    UnsupportedVersion(u32),
    /// A length prefix exceeds the remaining input.
    LengthOverrun,
    /// Bytes remain after the value.
    TrailingBytes,
    /// A bool, option tag, char or string holds an invalid encoding.
    InvalidValue(&'static str),
    /// Compound values nest deeper than [`MAX_DEPTH`].
    TooDeep,
    /// The format cannot represent what was asked of it.
    Unsupported(&'static str),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Message(message) => f.write_str(message),
            Error::UnexpectedEnd => f.write_str("unexpected end of snapshot"),
            Error::BadMagic => f.write_str("not a world snapshot"),
            Error::UnsupportedVersion(version) => {
                write!(f, "snapshot format version {version}, expected {VERSION}")
            }
            Error::LengthOverrun => f.write_str("length prefix exceeds the remaining input"),
            Error::TrailingBytes => f.write_str("trailing bytes after the snapshot"),
            Error::InvalidValue(what) => write!(f, "invalid {what}"),
            Error::TooDeep => f.write_str("snapshot nests too deeply"),
            Error::Unsupported(what) => write!(f, "unsupported, {what}"),
        }
    }
}

impl std::error::Error for Error {}

impl ser::Error for Error {
    fn custom<T: fmt::Display>(message: T) -> Self {
        Error::Message(message.to_string())
    }
}

impl de::Error for Error {
    fn custom<T: fmt::Display>(message: T) -> Self {
        Error::Message(message.to_string())
    }
}

/// Encodes `value` behind the snapshot header.
pub fn to_vec<T: Serialize + ?Sized>(value: &T) -> Result<Vec<u8>> {
    let mut serializer = Serializer { out: Vec::new() };
    serializer.out.extend_from_slice(&MAGIC);
    serializer.out.extend_from_slice(&VERSION.to_le_bytes());
    value.serialize(&mut serializer)?;
    Ok(serializer.out)
}

/// Decodes a value written by [`to_vec`]. Fails on a foreign magic, another
/// format version, malformed or truncated data, and trailing bytes.
pub fn from_slice<'de, T: Deserialize<'de>>(bytes: &'de [u8]) -> Result<T> {
    let mut deserializer = Deserializer {
        input: bytes,
        depth: 0,
    };
    if deserializer.take(MAGIC.len())? != MAGIC {
        return Err(Error::BadMagic);
    }
    let version = u32::from_le_bytes(deserializer.array()?);
    if version != VERSION {
        return Err(Error::UnsupportedVersion(version));
    }
    let value = T::deserialize(&mut deserializer)?;
    if !deserializer.input.is_empty() {
        return Err(Error::TrailingBytes);
    }
    Ok(value)
}

pub struct Serializer {
    out: Vec<u8>,
}

impl Serializer {
    fn write_len(&mut self, len: usize) {
        self.out.extend_from_slice(&(len as u64).to_le_bytes());
    }

    fn write_variant(&mut self, index: u32) {
        self.out.extend_from_slice(&index.to_le_bytes());
    }

    /// Starts a sequence or map. The length prefix is patched once the
    /// entries are counted, so a collection of unknown length encodes too.
    fn counted(&mut self) -> Counted<'_> {
        let len_at = self.out.len();
        self.write_len(0);
        Counted {
            serializer: self,
            len_at,
            count: 0,
        }
    }
}

macro_rules! serialize_scalars {
    ($($method:ident $ty:ty,)*) => {
        $(fn $method(self, value: $ty) -> Result<()> {
            self.out.extend_from_slice(&value.to_le_bytes());
            Ok(())
        })*
    };
}

impl<'a> ser::Serializer for &'a mut Serializer {
    type Ok = ();
    type Error = Error;
    type SerializeSeq = Counted<'a>;
    type SerializeTuple = Self;
    type SerializeTupleStruct = Self;
    type SerializeTupleVariant = Self;
    type SerializeMap = Counted<'a>;
    type SerializeStruct = Self;
    type SerializeStructVariant = Self;

    serialize_scalars! {
        serialize_i8 i8,
        serialize_i16 i16,
        serialize_i32 i32,
        serialize_i64 i64,
        serialize_i128 i128,
        serialize_u8 u8,
        serialize_u16 u16,
        serialize_u32 u32,
        serialize_u64 u64,
        serialize_u128 u128,
        serialize_f32 f32,
        serialize_f64 f64,
    }

    fn serialize_bool(self, value: bool) -> Result<()> {
        self.out.push(value as u8);
        Ok(())
    }

    fn serialize_char(self, value: char) -> Result<()> {
        self.serialize_u32(value as u32)
    }

    fn serialize_str(self, value: &str) -> Result<()> {
        self.serialize_bytes(value.as_bytes())
    }

    fn serialize_bytes(self, value: &[u8]) -> Result<()> {
        self.write_len(value.len());
        self.out.extend_from_slice(value);
        Ok(())
    }

    fn serialize_none(self) -> Result<()> {
        self.out.push(0);
        Ok(())
    }

    fn serialize_some<T: Serialize + ?Sized>(self, value: &T) -> Result<()> {
        self.out.push(1);
        value.serialize(self)
    }

    fn serialize_unit(self) -> Result<()> {
        Ok(())
    }

    fn serialize_unit_struct(self, _name: &'static str) -> Result<()> {
        Ok(())
    }

    fn serialize_unit_variant(
        self,
        _name: &'static str,
        variant_index: u32,
        _variant: &'static str,
    ) -> Result<()> {
        self.write_variant(variant_index);
        Ok(())
    }

    fn serialize_newtype_struct<T: Serialize + ?Sized>(
        self,
        _name: &'static str,
        value: &T,
    ) -> Result<()> {
        value.serialize(self)
    }

    fn serialize_newtype_variant<T: Serialize + ?Sized>(
        self,
        _name: &'static str,
        variant_index: u32,
        _variant: &'static str,
        value: &T,
    ) -> Result<()> {
        self.write_variant(variant_index);
        value.serialize(self)
    }

    fn serialize_seq(self, _len: Option<usize>) -> Result<Counted<'a>> {
        Ok(self.counted())
    }

    fn serialize_tuple(self, _len: usize) -> Result<Self> {
        Ok(self)
    }

    fn serialize_tuple_struct(self, _name: &'static str, _len: usize) -> Result<Self> {
        Ok(self)
    }

    fn serialize_tuple_variant(
        self,
        _name: &'static str,
        variant_index: u32,
        _variant: &'static str,
        _len: usize,
    ) -> Result<Self> {
        self.write_variant(variant_index);
        Ok(self)
    }

    fn serialize_map(self, _len: Option<usize>) -> Result<Counted<'a>> {
        Ok(self.counted())
    }

    fn serialize_struct(self, _name: &'static str, _len: usize) -> Result<Self> {
        Ok(self)
    }

    fn serialize_struct_variant(
        self,
        _name: &'static str,
        variant_index: u32,
        _variant: &'static str,
        _len: usize,
    ) -> Result<Self> {
        self.write_variant(variant_index);
        Ok(self)
    }

    fn is_human_readable(&self) -> bool {
        false
    }
}

/// An open sequence or map whose length prefix is still a placeholder.
pub struct Counted<'a> {
    serializer: &'a mut Serializer,
    len_at: usize,
    count: u64,
}

impl Counted<'_> {
    fn finish(self) -> Result<()> {
        let entries_at = self.len_at + 8;
        if self.count != 0 && self.serializer.out.len() == entries_at {
            return Err(Error::Unsupported("a collection of zero-sized entries"));
        }
        self.serializer.out[self.len_at..entries_at].copy_from_slice(&self.count.to_le_bytes());
        Ok(())
    }
}

impl ser::SerializeSeq for Counted<'_> {
    type Ok = ();
    type Error = Error;

    fn serialize_element<T: Serialize + ?Sized>(&mut self, value: &T) -> Result<()> {
        self.count += 1;
        value.serialize(&mut *self.serializer)
    }

    fn end(self) -> Result<()> {
        self.finish()
    }
}

impl ser::SerializeMap for Counted<'_> {
    type Ok = ();
    type Error = Error;

    fn serialize_key<T: Serialize + ?Sized>(&mut self, key: &T) -> Result<()> {
        self.count += 1;
        key.serialize(&mut *self.serializer)
    }

    fn serialize_value<T: Serialize + ?Sized>(&mut self, value: &T) -> Result<()> {
        value.serialize(&mut *self.serializer)
    }

    fn end(self) -> Result<()> {
        self.finish()
    }
}

macro_rules! serialize_fields {
    ($($trait:ident $method:ident,)*) => {
        $(impl ser::$trait for &mut Serializer {
            type Ok = ();
            type Error = Error;

            fn $method<T: Serialize + ?Sized>(&mut self, value: &T) -> Result<()> {
                value.serialize(&mut **self)
            }

            fn end(self) -> Result<()> {
                Ok(())
            }
        })*
    };
}

serialize_fields! {
    SerializeTuple serialize_element,
    SerializeTupleStruct serialize_field,
    SerializeTupleVariant serialize_field,
}

macro_rules! serialize_named_fields {
    ($($trait:ident,)*) => {
        $(impl ser::$trait for &mut Serializer {
            type Ok = ();
            type Error = Error;

            fn serialize_field<T: Serialize + ?Sized>(
                &mut self,
                _key: &'static str,
                value: &T,
            ) -> Result<()> {
                value.serialize(&mut **self)
            }

            fn end(self) -> Result<()> {
                Ok(())
            }
        })*
    };
}

serialize_named_fields! {
    SerializeStruct,
    SerializeStructVariant,
}

pub struct Deserializer<'de> {
    input: &'de [u8],
    depth: u32,
}

impl<'de> Deserializer<'de> {
    fn take(&mut self, len: usize) -> Result<&'de [u8]> {
        if len > self.input.len() {
            return Err(Error::UnexpectedEnd);
        }
        let (head, tail) = self.input.split_at(len);
        self.input = tail;
        Ok(head)
    }

    fn array<const N: usize>(&mut self) -> Result<[u8; N]> {
        let mut bytes = [0; N];
        bytes.copy_from_slice(self.take(N)?);
        Ok(bytes)
    }

    /// Reads a length prefix. Every entry it counts occupies at least one
    /// byte, so a prefix past the remaining input is never valid.
    fn len(&mut self) -> Result<usize> {
        let len = u64::from_le_bytes(self.array()?);
        if len > self.input.len() as u64 {
            return Err(Error::LengthOverrun);
        }
        Ok(len as usize)
    }

    fn prefixed(&mut self) -> Result<&'de [u8]> {
        let len = self.len()?;
        self.take(len)
    }

    fn str(&mut self) -> Result<&'de str> {
        std::str::from_utf8(self.prefixed()?).map_err(|_| Error::InvalidValue("UTF-8 string"))
    }

    /// Runs `decode` one nesting level down.
    fn nested<T>(&mut self, decode: impl FnOnce(&mut Self) -> Result<T>) -> Result<T> {
        if self.depth == MAX_DEPTH {
            return Err(Error::TooDeep);
        }
        self.depth += 1;
        let value = decode(self);
        self.depth -= 1;
        value
    }

    fn fields<V: Visitor<'de>>(&mut self, len: usize, visitor: V) -> Result<V::Value> {
        self.nested(|deserializer| {
            visitor.visit_seq(Entries {
                deserializer,
                left: len,
            })
        })
    }
}

macro_rules! deserialize_scalars {
    ($($method:ident $visit:ident $ty:ty,)*) => {
        $(fn $method<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
            visitor.$visit(<$ty>::from_le_bytes(self.array()?))
        })*
    };
}

impl<'de> de::Deserializer<'de> for &mut Deserializer<'de> {
    type Error = Error;

    deserialize_scalars! {
        deserialize_i8 visit_i8 i8,
        deserialize_i16 visit_i16 i16,
        deserialize_i32 visit_i32 i32,
        deserialize_i64 visit_i64 i64,
        deserialize_i128 visit_i128 i128,
        deserialize_u8 visit_u8 u8,
        deserialize_u16 visit_u16 u16,
        deserialize_u32 visit_u32 u32,
        deserialize_u64 visit_u64 u64,
        deserialize_u128 visit_u128 u128,
        deserialize_f32 visit_f32 f32,
        deserialize_f64 visit_f64 f64,
    }

    fn deserialize_any<V: Visitor<'de>>(self, _visitor: V) -> Result<V::Value> {
        Err(Error::Unsupported("the format is not self-describing"))
    }

    fn deserialize_ignored_any<V: Visitor<'de>>(self, _visitor: V) -> Result<V::Value> {
        Err(Error::Unsupported("the format is not self-describing"))
    }

    fn deserialize_identifier<V: Visitor<'de>>(self, _visitor: V) -> Result<V::Value> {
        Err(Error::Unsupported("the format stores no field names"))
    }

    fn deserialize_bool<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        match self.array()? {
            [0] => visitor.visit_bool(false),
            [1] => visitor.visit_bool(true),
            _ => Err(Error::InvalidValue("bool")),
        }
    }

    fn deserialize_char<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        let code = u32::from_le_bytes(self.array()?);
        let value = char::from_u32(code).ok_or(Error::InvalidValue("char"))?;
        visitor.visit_char(value)
    }

    fn deserialize_str<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        visitor.visit_borrowed_str(self.str()?)
    }

    fn deserialize_string<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        visitor.visit_borrowed_str(self.str()?)
    }

    fn deserialize_bytes<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        visitor.visit_borrowed_bytes(self.prefixed()?)
    }

    fn deserialize_byte_buf<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        visitor.visit_borrowed_bytes(self.prefixed()?)
    }

    fn deserialize_option<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        match self.array()? {
            [0] => visitor.visit_none(),
            [1] => self.nested(|deserializer| visitor.visit_some(deserializer)),
            _ => Err(Error::InvalidValue("option tag")),
        }
    }

    fn deserialize_unit<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        visitor.visit_unit()
    }

    fn deserialize_unit_struct<V: Visitor<'de>>(
        self,
        _name: &'static str,
        visitor: V,
    ) -> Result<V::Value> {
        visitor.visit_unit()
    }

    fn deserialize_newtype_struct<V: Visitor<'de>>(
        self,
        _name: &'static str,
        visitor: V,
    ) -> Result<V::Value> {
        self.nested(|deserializer| visitor.visit_newtype_struct(deserializer))
    }

    fn deserialize_seq<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        let len = self.len()?;
        self.fields(len, visitor)
    }

    fn deserialize_tuple<V: Visitor<'de>>(self, len: usize, visitor: V) -> Result<V::Value> {
        self.fields(len, visitor)
    }

    fn deserialize_tuple_struct<V: Visitor<'de>>(
        self,
        _name: &'static str,
        len: usize,
        visitor: V,
    ) -> Result<V::Value> {
        self.fields(len, visitor)
    }

    fn deserialize_map<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value> {
        let len = self.len()?;
        self.nested(|deserializer| {
            visitor.visit_map(Entries {
                deserializer,
                left: len,
            })
        })
    }

    fn deserialize_struct<V: Visitor<'de>>(
        self,
        _name: &'static str,
        fields: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value> {
        self.fields(fields.len(), visitor)
    }

    fn deserialize_enum<V: Visitor<'de>>(
        self,
        _name: &'static str,
        _variants: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value> {
        self.nested(|deserializer| visitor.visit_enum(deserializer))
    }

    fn is_human_readable(&self) -> bool {
        false
    }
}

/// The entries left in a sequence, map, tuple or struct.
struct Entries<'a, 'de> {
    deserializer: &'a mut Deserializer<'de>,
    left: usize,
}

impl<'de> SeqAccess<'de> for Entries<'_, 'de> {
    type Error = Error;

    fn next_element_seed<T: DeserializeSeed<'de>>(&mut self, seed: T) -> Result<Option<T::Value>> {
        if self.left == 0 {
            return Ok(None);
        }
        self.left -= 1;
        seed.deserialize(&mut *self.deserializer).map(Some)
    }

    fn size_hint(&self) -> Option<usize> {
        Some(self.left.min(MAX_SIZE_HINT))
    }
}

impl<'de> MapAccess<'de> for Entries<'_, 'de> {
    type Error = Error;

    fn next_key_seed<K: DeserializeSeed<'de>>(&mut self, seed: K) -> Result<Option<K::Value>> {
        if self.left == 0 {
            return Ok(None);
        }
        self.left -= 1;
        seed.deserialize(&mut *self.deserializer).map(Some)
    }

    fn next_value_seed<V: DeserializeSeed<'de>>(&mut self, seed: V) -> Result<V::Value> {
        seed.deserialize(&mut *self.deserializer)
    }

    fn size_hint(&self) -> Option<usize> {
        Some(self.left.min(MAX_SIZE_HINT))
    }
}

impl<'de> EnumAccess<'de> for &mut Deserializer<'de> {
    type Error = Error;
    type Variant = Self;

    fn variant_seed<V: DeserializeSeed<'de>>(self, seed: V) -> Result<(V::Value, Self)> {
        let index = u32::from_le_bytes(self.array()?);
        let variant = seed.deserialize(IntoDeserializer::<Error>::into_deserializer(index))?;
        Ok((variant, self))
    }
}

impl<'de> VariantAccess<'de> for &mut Deserializer<'de> {
    type Error = Error;

    fn unit_variant(self) -> Result<()> {
        Ok(())
    }

    fn newtype_variant_seed<T: DeserializeSeed<'de>>(self, seed: T) -> Result<T::Value> {
        seed.deserialize(self)
    }

    fn tuple_variant<V: Visitor<'de>>(self, len: usize, visitor: V) -> Result<V::Value> {
        self.fields(len, visitor)
    }

    fn struct_variant<V: Visitor<'de>>(
        self,
        fields: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value> {
        self.fields(fields.len(), visitor)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::de::DeserializeOwned;
    use serde::{Deserialize, Serialize};
    use std::collections::{BTreeMap, HashMap};
    use std::fmt::Debug;

    #[derive(Debug, PartialEq, Serialize, Deserialize)]
    struct Unit;

    #[derive(Debug, PartialEq, Serialize, Deserialize)]
    struct Meters(f32);

    #[derive(Debug, PartialEq, Serialize, Deserialize)]
    struct Pair(i8, String);

    #[derive(Debug, PartialEq, Serialize, Deserialize)]
    enum Shape {
        Empty,
        Ball(f32),
        Segment(u8, i64),
        Compound { solid: bool, parts: Vec<Shape> },
    }

    #[derive(Debug, PartialEq, Serialize, Deserialize)]
    struct Body {
        unit: Unit,
        mass: Meters,
        pair: Pair,
        shape: Shape,
        parent: Option<Box<Body>>,
        tags: Vec<String>,
        grid: [u16; 3],
        named: BTreeMap<String, Vec<u32>>,
    }

    #[derive(Debug, PartialEq, Serialize, Deserialize)]
    enum Chain {
        End,
        Link(Box<Chain>),
    }

    /// A byte string, which a plain `Vec<u8>` would encode as a sequence.
    #[derive(Debug, PartialEq)]
    struct Blob<'a>(&'a [u8]);

    impl Serialize for Blob<'_> {
        fn serialize<S: ser::Serializer>(
            &self,
            serializer: S,
        ) -> std::result::Result<S::Ok, S::Error> {
            serializer.serialize_bytes(self.0)
        }
    }

    impl<'de> Deserialize<'de> for Blob<'de> {
        fn deserialize<D: de::Deserializer<'de>>(
            deserializer: D,
        ) -> std::result::Result<Self, D::Error> {
            <&[u8]>::deserialize(deserializer).map(Blob)
        }
    }

    /// Serializes through an iterator that cannot report its length.
    struct Evens(Vec<u32>);

    impl Serialize for Evens {
        fn serialize<S: ser::Serializer>(
            &self,
            serializer: S,
        ) -> std::result::Result<S::Ok, S::Error> {
            serializer.collect_seq(self.0.iter().filter(|value| *value % 2 == 0))
        }
    }

    /// Records which representation the format asks types for.
    #[derive(Debug, PartialEq)]
    struct HumanReadable(bool);

    impl Serialize for HumanReadable {
        fn serialize<S: ser::Serializer>(
            &self,
            serializer: S,
        ) -> std::result::Result<S::Ok, S::Error> {
            let readable = serializer.is_human_readable();
            serializer.serialize_bool(readable)
        }
    }

    impl<'de> Deserialize<'de> for HumanReadable {
        fn deserialize<D: de::Deserializer<'de>>(
            deserializer: D,
        ) -> std::result::Result<Self, D::Error> {
            let readable = deserializer.is_human_readable();
            bool::deserialize(deserializer).map(|written| HumanReadable(written || readable))
        }
    }

    fn sample_body() -> Body {
        let parent = Body {
            unit: Unit,
            mass: Meters(0.25),
            pair: Pair(i8::MIN, String::new()),
            shape: Shape::Empty,
            parent: None,
            tags: Vec::new(),
            grid: [0; 3],
            named: BTreeMap::new(),
        };
        Body {
            unit: Unit,
            mass: Meters(-12.5),
            pair: Pair(7, "h\u{e9}llo \u{1f30d}".to_string()),
            shape: Shape::Compound {
                solid: true,
                parts: vec![Shape::Ball(1.5), Shape::Segment(3, -9), Shape::Empty],
            },
            parent: Some(Box::new(parent)),
            tags: vec!["a".to_string(), "bc".to_string()],
            grid: [1, 2, u16::MAX],
            named: BTreeMap::from([
                ("one".to_string(), vec![1]),
                ("none".to_string(), Vec::new()),
            ]),
        }
    }

    fn round_trip<T: Serialize + DeserializeOwned + PartialEq + Debug>(value: T) {
        let bytes = to_vec(&value).unwrap();
        assert_eq!(from_slice::<T>(&bytes).unwrap(), value);
    }

    /// The header followed by `payload`.
    fn framed(payload: &[u8]) -> Vec<u8> {
        let mut bytes = MAGIC.to_vec();
        bytes.extend_from_slice(&VERSION.to_le_bytes());
        bytes.extend_from_slice(payload);
        bytes
    }

    #[test]
    fn scalars_round_trip() {
        round_trip(false);
        round_trip(true);
        round_trip((i8::MIN, i8::MAX, u8::MAX));
        round_trip((i16::MIN, i16::MAX, u16::MAX));
        round_trip((i32::MIN, i32::MAX, u32::MAX));
        round_trip((i64::MIN, i64::MAX, u64::MAX));
        round_trip((i128::MIN, i128::MAX, u128::MAX));
        round_trip((isize::MIN, isize::MAX, usize::MAX));
        round_trip((
            f32::MIN,
            f32::MAX,
            f32::MIN_POSITIVE,
            f32::INFINITY,
            -0.0f32,
        ));
        round_trip((
            f64::MIN,
            f64::MAX,
            f64::MIN_POSITIVE,
            f64::NEG_INFINITY,
            -0.0f64,
        ));
        round_trip(('a', '\u{e9}', '\u{10ffff}'));
        round_trip(());
    }

    #[test]
    fn nan_payload_bits_survive() {
        let nan = f32::from_bits(0x7fc0_1234);
        let wide = f64::from_bits(0x7ff8_0000_dead_beef);
        let bytes = to_vec(&(nan, wide)).unwrap();
        let (a, b) = from_slice::<(f32, f64)>(&bytes).unwrap();
        assert_eq!(a.to_bits(), nan.to_bits());
        assert_eq!(b.to_bits(), wide.to_bits());
    }

    #[test]
    fn strings_and_bytes_round_trip() {
        round_trip(String::new());
        round_trip("snapshot \u{2713}".to_string());

        let bytes = to_vec("borrowed").unwrap();
        assert_eq!(from_slice::<&str>(&bytes).unwrap(), "borrowed");

        let blob = Blob(&[0, 255, 7]);
        let bytes = to_vec(&blob).unwrap();
        assert_eq!(bytes, framed(&[3, 0, 0, 0, 0, 0, 0, 0, 0, 255, 7]));
        assert_eq!(from_slice::<Blob>(&bytes).unwrap(), blob);
    }

    #[test]
    fn structs_and_enums_round_trip() {
        round_trip(Unit);
        round_trip(Meters(3.5));
        round_trip(Pair(-1, "x".to_string()));
        round_trip(Shape::Empty);
        round_trip(Shape::Ball(2.0));
        round_trip(Shape::Segment(255, i64::MIN));
        round_trip(Shape::Compound {
            solid: false,
            parts: vec![Shape::Compound {
                solid: true,
                parts: Vec::new(),
            }],
        });
        round_trip(sample_body());
    }

    #[test]
    fn options_round_trip() {
        round_trip(None::<u32>);
        round_trip(Some(9u32));
        round_trip(Some(None::<String>));
        round_trip(Some(Some("x".to_string())));
        round_trip(vec![None, Some(Unit)]);
    }

    #[test]
    fn sequences_and_maps_round_trip() {
        round_trip(Vec::<u64>::new());
        round_trip(vec![1u8, 2, 3]);
        round_trip(vec![vec![1.5f64], Vec::new(), vec![2.5, 3.5]]);
        round_trip((1u8, "two".to_string(), [3u32; 4]));
        round_trip(HashMap::from([(1u16, 'a'), (2, 'b')]));
        round_trip(BTreeMap::from([
            ("k".to_string(), Some(vec![Shape::Ball(1.0)])),
            ("empty".to_string(), None),
        ]));
        round_trip(BTreeMap::<u8, u8>::new());
    }

    #[test]
    fn a_collection_of_unknown_length_gets_its_count() {
        let bytes = to_vec(&Evens(vec![1, 2, 3, 4, 6])).unwrap();
        assert_eq!(from_slice::<Vec<u32>>(&bytes).unwrap(), [2, 4, 6]);
    }

    #[test]
    fn the_layout_is_fixed() {
        let value = (
            0x0102u16,
            -2i32,
            1.0f32,
            true,
            'A',
            "hi",
            Some(7u8),
            None::<u8>,
            vec![1u16, 2],
            Shape::Segment(9, -1),
            BTreeMap::from([(5u8, false)]),
        );
        #[rustfmt::skip]
        let payload = [
            0x02, 0x01,
            0xfe, 0xff, 0xff, 0xff,
            0x00, 0x00, 0x80, 0x3f,
            0x01,
            0x41, 0x00, 0x00, 0x00,
            0x02, 0, 0, 0, 0, 0, 0, 0, b'h', b'i',
            0x01, 0x07,
            0x00,
            0x02, 0, 0, 0, 0, 0, 0, 0, 0x01, 0x00, 0x02, 0x00,
            0x02, 0x00, 0x00, 0x00, 0x09, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
            0x01, 0, 0, 0, 0, 0, 0, 0, 0x05, 0x00,
        ];
        let bytes = to_vec(&value).unwrap();
        assert_eq!(&bytes[..8], b"FSRW\x01\x00\x00\x00");
        assert_eq!(&bytes[8..], payload);
    }

    #[test]
    fn binary_representations_are_requested() {
        let bytes = to_vec(&HumanReadable(true)).unwrap();
        assert_eq!(
            from_slice::<HumanReadable>(&bytes).unwrap(),
            HumanReadable(false)
        );
    }

    #[test]
    fn every_truncation_is_rejected() {
        let bytes = to_vec(&sample_body()).unwrap();
        assert!(from_slice::<Body>(&bytes).is_ok());
        for len in 0..bytes.len() {
            assert!(
                from_slice::<Body>(&bytes[..len]).is_err(),
                "a {len} byte prefix of {} decoded",
                bytes.len()
            );
        }
    }

    #[test]
    fn an_oversized_length_prefix_is_rejected() {
        let huge = framed(&u64::MAX.to_le_bytes());
        assert_eq!(from_slice::<Vec<u8>>(&huge), Err(Error::LengthOverrun));
        assert_eq!(from_slice::<Vec<Body>>(&huge), Err(Error::LengthOverrun));
        assert_eq!(from_slice::<String>(&huge), Err(Error::LengthOverrun));
        assert_eq!(from_slice::<Blob>(&huge), Err(Error::LengthOverrun));
        assert_eq!(
            from_slice::<HashMap<u8, u8>>(&huge),
            Err(Error::LengthOverrun)
        );

        // One element more than the bytes that follow.
        let mut short = framed(&4u64.to_le_bytes());
        short.extend_from_slice(&[1, 2, 3]);
        assert_eq!(from_slice::<Vec<u8>>(&short), Err(Error::LengthOverrun));
        assert_eq!(from_slice::<String>(&short), Err(Error::LengthOverrun));
    }

    #[test]
    fn a_foreign_header_is_rejected() {
        let good = to_vec(&7u8).unwrap();
        assert_eq!(from_slice::<u8>(&good), Ok(7));

        let mut magic = good.clone();
        magic[0] ^= 0x20;
        assert_eq!(from_slice::<u8>(&magic), Err(Error::BadMagic));

        let mut version = good.clone();
        version[4] = VERSION as u8 + 1;
        assert_eq!(
            from_slice::<u8>(&version),
            Err(Error::UnsupportedVersion(VERSION + 1))
        );

        assert_eq!(from_slice::<u8>(&[]), Err(Error::UnexpectedEnd));
        assert_eq!(from_slice::<u8>(&good[..5]), Err(Error::UnexpectedEnd));
        // A headerless payload.
        assert!(from_slice::<u8>(&good[8..]).is_err());
    }

    #[test]
    fn trailing_bytes_are_rejected() {
        let mut bytes = to_vec(&sample_body()).unwrap();
        bytes.push(0);
        assert_eq!(from_slice::<Body>(&bytes), Err(Error::TrailingBytes));
    }

    #[test]
    fn invalid_encodings_are_rejected() {
        assert_eq!(
            from_slice::<bool>(&framed(&[2])),
            Err(Error::InvalidValue("bool"))
        );
        assert_eq!(
            from_slice::<Option<u8>>(&framed(&[2, 0])),
            Err(Error::InvalidValue("option tag"))
        );
        assert_eq!(
            from_slice::<char>(&framed(&0xd800u32.to_le_bytes())),
            Err(Error::InvalidValue("char"))
        );
        let mut text = framed(&2u64.to_le_bytes());
        text.extend_from_slice(&[0xc3, 0x28]);
        assert_eq!(
            from_slice::<String>(&text),
            Err(Error::InvalidValue("UTF-8 string"))
        );
        // Variant index past the last variant.
        assert!(matches!(
            from_slice::<Shape>(&framed(&4u32.to_le_bytes())),
            Err(Error::Message(_))
        ));
    }

    #[test]
    fn self_describing_requests_are_rejected() {
        let bytes = to_vec(&1u8).unwrap();
        assert!(matches!(
            from_slice::<de::IgnoredAny>(&bytes),
            Err(Error::Unsupported(_))
        ));
    }

    #[test]
    fn nesting_is_capped() {
        fn chain(links: u32) -> Chain {
            (0..links).fold(Chain::End, |inner, _| Chain::Link(Box::new(inner)))
        }
        // Each link costs an enum level, and so does the end.
        round_trip(chain(MAX_DEPTH - 1));
        let bytes = to_vec(&chain(MAX_DEPTH)).unwrap();
        assert_eq!(from_slice::<Chain>(&bytes), Err(Error::TooDeep));

        // Deep enough to overflow the stack if it were followed.
        let hostile = framed(&1u32.to_le_bytes().repeat(1 << 20));
        assert_eq!(from_slice::<Chain>(&hostile), Err(Error::TooDeep));
    }

    #[test]
    fn zero_sized_entries_are_refused_when_encoding() {
        assert!(matches!(to_vec(&vec![(), ()]), Err(Error::Unsupported(_))));
        assert!(matches!(
            to_vec(&BTreeMap::from([((), Unit)])),
            Err(Error::Unsupported(_))
        ));
        round_trip(Vec::<()>::new());

        // A hostile count of them ends at the length check, not in a loop.
        let hostile = framed(&u64::MAX.to_le_bytes());
        assert_eq!(from_slice::<Vec<()>>(&hostile), Err(Error::LengthOverrun));
    }

    #[test]
    fn arbitrary_bytes_never_panic() {
        let good = to_vec(&sample_body()).unwrap();
        let mut state = 0x2545_f491_4f6c_dd1du64;
        let mut next = move || {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            state
        };
        for _ in 0..20_000 {
            let mut bytes = good.clone();
            for _ in 0..1 + next() % 4 {
                let at = 8 + (next() as usize) % (bytes.len() - 8);
                bytes[at] = next() as u8;
            }
            let _ = from_slice::<Body>(&bytes);
        }
        for _ in 0..2_000 {
            let len = (next() % 64) as usize;
            let noise: Vec<u8> = (0..len).map(|_| next() as u8).collect();
            let _ = from_slice::<Body>(&framed(&noise));
        }
    }
}
