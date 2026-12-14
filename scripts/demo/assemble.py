#!/usr/bin/env python3
"""Turns the frames of a demo run into docs/brand/demo.gif, demo.mp4 and demo-poster.png.

    scripts/demo/assemble.py <scratch>/frames [--out docs/brand] [--keep <folder for the chosen frames>]

The cut list below picks frames by their real time inside each scene, at 12 a second, so the video is 20 seconds long. A
GIF over 8 MB is brought down by lowering the frame rate, then the width, never by shortening it. Needs gifski on PATH
(cargo install gifski) and the Swift toolchain for the MP4.
"""
import json, os, shutil, subprocess, sys, tempfile

FPS = 12
GIF_LIMIT = 8 * 1024 * 1024
MP4_LIMIT = 1024 * 1024
MP4_BITRATE = 380_000
HERE = os.path.dirname(os.path.abspath(__file__))


def pick(frames, scene, start, length):
    """Frames of `scene` from `start` seconds after its first frame, `length` seconds, one every 1/FPS of real time."""
    own = [f for f in frames if f["scene"] == scene]
    if not own:
        sys.exit(f"no frames in scene {scene}")
    t0 = own[0]["t"] + start
    out = []
    for i in range(round(length * FPS)):
        want = t0 + i / FPS
        out.append(min(own, key=lambda f: abs(f["t"] - want)))
    return out


def cut(frames):
    # Each entry: scene, seconds into the scene, seconds shown. Recording is real time up to its first seconds, then the stop.
    parts = [
        ("idle", 1.2, 1.2),         # the empty library, the pointer arrives
        ("menu-start", 0.0, 1.5),   # the menu bar menu opens and Start Recording is chosen
        ("recording", 4.0, 6.0),    # both lanes move: the microphone first, then the call (from 6 s)
        ("menu-stop", 0.0, 1.6),    # later in the call: the menu again, Stop Recording
        ("transcribing", 0.0, 1.2), # the meeting is saved and the real transcription starts
        ("transcript", 0.0, 3.1),   # the transcript with its speakers and chapters
        ("playing", 0.0, 5.5),      # a click on a line plays from it
    ]
    chosen = []
    for scene, start, length in parts:
        chosen += pick(frames, scene, start, length)
    return chosen


def gifski(frames_dir, out, fps, width):
    every = sorted(os.path.join(frames_dir, f) for f in os.listdir(frames_dir) if f.endswith(".png"))
    # gifski plays PNG input at --fps, so a lower rate needs fewer frames, taken evenly, to keep the 20 seconds.
    files = [every[min(len(every) - 1, round(k * FPS / fps))] for k in range(round(len(every) * fps / FPS))]
    subprocess.run(["gifski", "--quiet", "--fps", str(fps), "--width", str(width), "--quality", "90", "-o", out, *files], check=True)
    return os.path.getsize(out)


def main():
    src = sys.argv[1]
    out_dir = sys.argv[sys.argv.index("--out") + 1] if "--out" in sys.argv else os.path.join(HERE, "..", "..", "docs", "brand")
    frames = json.load(open(os.path.join(src, "frames.json")))
    chosen = cut(frames)
    with tempfile.TemporaryDirectory(prefix="demo-frames.") as work:
        for i, f in enumerate(chosen):
            shutil.copy(os.path.join(src, f["file"]), os.path.join(work, f"{i:04d}.png"))
        seconds = len(chosen) / FPS
        print(f"{len(chosen)} frames, {seconds:.1f} s at {FPS} fps")

        # The ladder: frame rate first, then width. The length never changes.
        gif = os.path.join(out_dir, "demo.gif")
        for width in (800, 720, 640, 560):
            for fps in (12, 10, 8):
                size = gifski(work, gif, fps, width)
                print(f"gif {width} px, {fps} fps: {size / 1e6:.2f} MB")
                if size <= GIF_LIMIT:
                    break
            else:
                continue
            break
        else:
            sys.exit("the GIF is still over 8 MB at the lowest rate and width")

        mp4 = os.path.join(out_dir, "demo.mp4")
        subprocess.run(["swift", os.path.join(HERE, "encode-mp4.swift"), work, str(FPS), str(MP4_BITRATE), mp4], check=True)
        if os.path.getsize(mp4) >= MP4_LIMIT:
            sys.exit(f"demo.mp4 is {os.path.getsize(mp4)} bytes, over the 1 MB limit")

        # The poster is a frame where the transcript, chapters and speakers show.
        poster = pick(frames, "playing", 1.0, 1 / FPS)[0]
        shutil.copy(os.path.join(src, poster["file"]), os.path.join(out_dir, "demo-poster.png"))
        if "--keep" in sys.argv:
            shutil.copytree(work, sys.argv[sys.argv.index("--keep") + 1], dirs_exist_ok=True)
    print("wrote", gif, mp4, os.path.join(out_dir, "demo-poster.png"))


if __name__ == "__main__":
    main()
