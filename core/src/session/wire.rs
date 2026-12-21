//! Decode the original text so duplicate members and whitespace count on every binding.
use serde::de::{self, DeserializeSeed, MapAccess, SeqAccess, Visitor};
use serde_json::{Map, Value};
use std::fmt;

pub(super) const MAX_BYTES: usize = 16 * 1024;
pub(super) const LIMIT: usize = 64;

pub(super) fn parse(text: &str) -> Option<Value> {
    parse_bounded(text, MAX_BYTES)
}

pub(super) fn parse_bounded(text: &str, limit: usize) -> Option<Value> {
    if text.len() > limit {
        return None;
    }
    let mut decoder = serde_json::Deserializer::from_str(text);
    let value = Depth(0).deserialize(&mut decoder).ok()?;
    decoder.end().ok()?;
    value.is_object().then_some(value)
}

#[derive(Clone, Copy)]
struct Depth(u8);

impl<'de> DeserializeSeed<'de> for Depth {
    type Value = Value;
    fn deserialize<D: de::Deserializer<'de>>(self, decoder: D) -> Result<Value, D::Error> {
        decoder.deserialize_any(self)
    }
}

impl Depth {
    fn child<E: de::Error>(self) -> Result<Self, E> {
        if self.0 >= 8 {
            return Err(E::custom("too deep"));
        }
        Ok(Self(self.0 + 1))
    }
}

impl<'de> Visitor<'de> for Depth {
    type Value = Value;
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("bounded session JSON")
    }

    fn visit_map<M: MapAccess<'de>>(self, mut input: M) -> Result<Value, M::Error> {
        let child = self.child()?;
        let mut map = Map::new();
        while let Some(key) = input.next_key::<String>()? {
            if map.len() == LIMIT || map.contains_key(&key) {
                return Err(de::Error::custom("duplicate or excess member"));
            }
            map.insert(key, input.next_value_seed(child)?);
        }
        Ok(Value::Object(map))
    }

    fn visit_seq<S: SeqAccess<'de>>(self, mut input: S) -> Result<Value, S::Error> {
        let child = self.child()?;
        let mut values = Vec::new();
        while let Some(item) = input.next_element_seed(child)? {
            if values.len() == LIMIT {
                return Err(de::Error::custom("excess element"));
            }
            values.push(item);
        }
        Ok(Value::Array(values))
    }

    fn visit_str<E>(self, value: &str) -> Result<Value, E> {
        Ok(value.into())
    }
    fn visit_bool<E>(self, value: bool) -> Result<Value, E> {
        Ok(value.into())
    }
    fn visit_unit<E>(self) -> Result<Value, E> {
        Ok(Value::Null)
    }
    fn visit_u64<E>(self, value: u64) -> Result<Value, E> {
        Ok(value.into())
    }
    fn visit_i64<E>(self, value: i64) -> Result<Value, E> {
        Ok(value.into())
    }
    fn visit_f64<E>(self, value: f64) -> Result<Value, E> {
        Ok(value.into())
    }
}
