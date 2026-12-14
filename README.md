# InkSync Notes

## packages/ink_core (done, tested)
Pure-Dart ink engine, shared by Android (Tab S7) and Windows via Flutter FFI-free import.

| Module | What it does |
|---|---|
| one_euro_filter | adaptive tremor filter, smoothing 0..1 |
| spline | centripetal Catmull-Rom resampling |
| stroke_mesh | pressure/tilt/velocity width, calligraphy nib, round caps |
| stroke_builder | live pipeline + 2-point prediction for front-buffer ink |
| rtree | dynamic R-Tree (insert/remove/search) |
| codec | delta + varint binary stroke format |
| crdt | op-based CRDT, state vectors, gap buffer, wire format |
| shape_recognizer | line / ellipse / triangle / rectangle / polygon, 15° snap |
| edit_tools | stroke eraser, precision eraser, lasso |

Run: `cd packages/ink_core && dart pub get && dart analyze && dart run test/ink_core_test.dart`

## packages/ink_store (done, tested)
Library (folders, tags, trash, Arabic-aware search, per-field LWW), crash-safe op log,
LAN sync (WebSocket + UDP beacon + reconnect).
Run: `cd packages/ink_store && dart pub get && dart run test/store_test.dart`

## apps/inksync (Flutter UI: written, NOT yet compiled on a device)
Library screen, notebook canvas, toolbar, paper templates.
The state layer (`lib/state/*`) is verified headless:
`cd tools/state_check && dart pub get && dart run test/app_e2e_test.dart`
Build: `cd apps/inksync && flutter create . --platforms=android,windows && flutter run`

## PDF (import + annotate)
- `AppState.importPdf` stores the file content-addressed (sha256) and creates one notebook page per PDF page,
  each with a `PageBg.pdf` background (annotation space 1200 wide, aspect from the PDF).
- The PDF travels to your other device in verified 48 KB chunks (resumable, corruption-safe).
- Rendering uses `pdfrx` (PDFium) in `lib/pdf/pdf_service.dart` — the only file that touches the PDF library.
  NOT yet compiled on a device: if pdfrx's API differs in your resolved version, only that file needs adjusting.

## Getting the APK / Windows app
1. Push this folder to a GitHub repo (keep `.github/workflows/build.yml`).
2. GitHub -> Actions -> "Build InkSync (APK + Windows)" -> Run workflow.
3. When it finishes, download `InkSync-android-apk` (app-release.apk) and `InkSync-windows` (run inksync.exe).
Local alternative: `cd apps/inksync && flutter create . --platforms=android,windows && python3 ../../tools/patch_android_manifest.py android/app/src/main/AndroidManifest.xml && flutter build apk --release`

## Export (pure Dart, verified with MuPDF)
`exportPdf` (vector ink, paper, PDF-page backgrounds), `exportSvg`, `encodePng`; PNG of a page is rasterised in Flutter.
Check visually: `cd packages/ink_core && dart run bin/export_demo.dart /tmp/out && python3 ../../tools/verify_export.py /tmp/out`
Known limit: PDFs you imported are exported with the original pages as images (not searchable/selectable text).

## Audio linked to handwriting
Record while writing; each stroke keeps its wall-clock start, so tapping ink during playback seeks to the moment it was written,
and unwritten strokes are ghosted while replaying. Recordings, bookmarks and the audio file sync like everything else.
Pause = saves the current part and starts a new one on resume (keeps stroke/audio timing exact).
Logic (ops, timeline, seek, sync, cleanup) is tested headless; the microphone/player plugins (`lib/audio/audio_service.dart`) are not yet run on a device.
