//! How a meeting's audio is laid out in its folder. Keys match the original recorder's manifest.

use serde::{Deserialize, Serialize};

pub const RATE: u32 = 48_000;
/// 20 ms of mono audio, the original's chunk.
pub const CHUNK_FRAMES: usize = (RATE / 50) as usize;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Format {
    Mono,
    Stereo,
    Separate,
}

impl Format {
    pub const ALL: [Format; 3] = [Format::Mono, Format::Stereo, Format::Separate];

    pub fn key(self) -> &'static str {
        match self {
            Format::Mono => "mono",
            Format::Stereo => "stereo",
            Format::Separate => "separate",
        }
    }

    /// Unknown keys read as mono, like the original.
    pub fn from_key(key: &str) -> Format {
        Format::ALL.into_iter().find(|f| f.key() == key).unwrap_or(Format::Mono)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_round_trip_and_unknown_is_mono() {
        for f in Format::ALL {
            assert_eq!(Format::from_key(f.key()), f);
        }
        assert_eq!(Format::from_key("ogg"), Format::Mono);
    }
}
