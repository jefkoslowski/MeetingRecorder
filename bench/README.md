# Bench

A small test suite for the transcription and the speakers: it runs the app's own command line (its executable, run with `transcribe`, `transcribe-file` and `diarize`) over a set of recordings and scores the result. Use it to check a change, or to compare another speech or speaker model against what the app does now.

```bash
scripts/test.sh                       # builds the app the bench drives
bench/run.py --engine whisper         # the eight cases in fixtures/, with one engine (whisper, apple or parakeet)
bench/run.py --ami                    # plus the first 5 minutes of a real AMI meeting (downloads about 170 MB once)
bench/run.py --ami --ami-minutes 0    # the whole 17 minute meeting
bench/run.py --ami --check            # fail when a case scores below the engine's thresholds
bench/run.py --engine parakeet --check --json parakeet.json   # fail below its thresholds, keep the scores
bench/run.py --case room music        # only some cases
```

Only Python's standard library is needed, plus ffmpeg for the AMI download. The speech and speaker models are the app's own, downloaded on first use as usual.

## The cases

| Case | What it tests |
|---|---|
| `call` | You on a headset, three people on the other side who interrupt each other and say "yeah" in between |
| `call-speakers` | The same call through speakers: the other side leaks into your mic, 40 ms late |
| `room` | Two people share your mic, two people on the other side |
| `music` | The other side talks with music playing in the background |
| `import` | The `call` as one mixed file, as if dropped on the app |
| `silence` | Twenty seconds of room noise: the transcript must be empty |
| `noisy-mic` | `call` with the mic's noise floor at about −32 dBFS under speech peaking near −17 dBFS, like a cheap or onboard mic (#27) |
| `silent-mic` | `call` with nobody speaking on your side: the mic only hears room noise at about −38 dBFS, and no line may be yours (`invented` stays 0) |
| `ami-ES2004a-import` | A real four-person meeting as one mixed file (with `--ami`, the first 5 minutes by default) |
| `ami-ES2004a-call` | The same meeting as a call: one person's headset is your mic, the other three are the computer audio |

Each case in `fixtures/` has its audio as Opus (like the app's own recordings) and a `truth.json` with every line: who said it, on which side, when, and the words.

## The columns

- **found**: words of the script that are in the transcript, near the right moment
- **side**: of those, on the right side of the call (you or the other side)
- **person**: of those, with the right person (labels are matched to people one to one)
- **leaked**: lines of yours that are really the other side coming through your speakers
- **lines**: lines in the transcript, only for `silence`
- **speakers**: voices told apart, out of the voices in the case
- **speaker error**: share of speech that `diarize` gives to the wrong speaker (imports only)
- **seconds**: how long the transcription took

For AMI there is no script, so side and person are measured by who was speaking during each line, weighted by its words.

## In CI

The bar is `thresholds.json`, the original's. An engine that does not reach it on a case has a file of its own, `thresholds-<engine>.json`, with the scores it was recorded at (a few points under, so a run does not fail by chance). The case still fails when a change makes that engine worse. Where they differ from `thresholds.json`, the engine is below the original's bar: that is what the table of recorded runs in the pull request shows, not a promise. The speaker error of `import` is the speaker model's, the same for every engine. A change that makes an engine better can raise its thresholds in the same change.

## Making new cases

The fixtures come from the original project (MIT), generated from the scripts in `bench/scripts/`, meetings of a small team working on Omarchy, with [piper](https://github.com/OHF-Voice/piper1-gpl) voices that are in the public domain or CC0 (Joe, John, Kristin, Norman and Cori from [piper-voices](https://huggingface.co/rhasspy/piper-voices)):

```bash
bench/generate.py ~/path/to/piper-voices
```

A script line is `speaker|gap|text`, where the gap is the seconds after the previous line ends; a negative gap makes them talk at the same time. The generated files are committed, so running the bench does not need piper.

## Licenses

The generated fixtures are CC0. AMI is © the AMI Consortium, [CC BY 4.0](https://groups.inf.ed.ac.uk/ami/corpus/license.shtml); its speaker annotations come from [pyannote/AMI-diarization-setup](https://github.com/pyannote/AMI-diarization-setup). Neither is stored in this repository: `--ami` downloads them to `bench/.cache/`.
