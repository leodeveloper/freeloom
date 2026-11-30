# FreeLoom

A lightweight native macOS screen & camera recorder inspired by Loom, built with Swift, ScreenCaptureKit, AVFoundation, CoreImage, and Metal.

## Features

- **Screen + Floating Circle Face**: Records your display with your webcam inside a draggable, resizable circular bubble in the corner.
- **Click Circle -> Face Only**: Click directly on your little circular face (before or *during* a live recording) to smoothly transition the recording to **Face Only**—hiding your screen completely from the recorded video.
- **Move Back While Recording**: Click **"Back to Screen + Face"** (or click the camera preview / menu bar shortcut) at any time while recording to smoothly return to Screen + Little Circle Face inside the same continuous MP4 file.
- **Saves Directly to Desktop as `.mp4`**: Hardware-accelerated H.264 video + 48 kHz stereo AAC audio (microphone + optional system audio), written straight to `~/Desktop/FreeLoom Recording YYYY-MM-DD at HH.mm.ss.mp4`.
- **Clean Capture**: FreeLoom's floating controls and overlays are excluded from ScreenCaptureKit so toolbar buttons never clutter your recorded video.

## Build & Run

```bash
./scripts/build_app.sh
open build/FreeLoom.app
```

## Run Tests

```bash
swift run FreeLoomTestRunner
```
