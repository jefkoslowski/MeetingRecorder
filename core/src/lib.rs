//! The recorder's logic with no Apple frameworks: file layouts, the manifest, meters, mixing,
//! leveling, timelines, the on-disk session store and the export plan. The Swift app only
//! captures audio, encodes AAC/FLAC and draws the UI; it reaches this crate through `ffi`.

pub mod actions;
pub mod agent;
pub mod chapters;
pub mod diarize;
pub mod export;
pub mod ffi;
pub mod format;
pub mod languages;
pub mod gain_share;
pub mod identity;
pub mod library;
pub mod manifest;
pub mod meter;
pub mod microphones;
pub mod notes;
pub mod naming;
pub mod result;
pub mod session;
pub mod speech_level;
pub mod stt_models;
pub mod support;
pub mod timeline;
pub mod track;
pub mod transcript;
pub mod transcribe;
pub mod update;
pub mod waveform;
pub mod webcam;

#[cfg(test)]
pub(crate) mod testutil;
