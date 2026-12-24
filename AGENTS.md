# AGENTS.md

Guidance for agents and people who change this repository. `CLAUDE.md` is a symlink to this file.

mcrysden is a native macOS viewer for crystal and molecular structures, ported from XCrySDen 1.6.2.
It is a plain SwiftPM package: Swift with AppKit, SwiftUI and Metal, plus C for parsing, bond search,
symmetry and one rasteriser. There is no Xcode project, app bundle, nib or Info.plist.

## Workflow: implement, review and fix, document

The primary agent plans parallel implementations, dispatches subagents, and reviews their combined work.
Subagents implement, and fix the issues that the review raises.

1. For work with several components, dispatch independent subagents in parallel. Give each one its own
   clone or worktree and a list of files it owns, so that branches merge cleanly.
2. The primary agent reviews the combined result and sends each issue back to the subagent session that
   wrote the code. Repeat until the review finds nothing.
3. When the loop is clean, update the documentation and commit. Make the smallest version bump
   (`App.appVersion`) unless the user asks for none. The user decides larger bumps.

When the user names a specific subagent type, do not use another type without asking.

## Build and verify

CI runs these commands in order on `macos-26`:

```bash
swift build
swift test
zsh scripts/smoke.sh     # release build and headless export; run it after render, export or CLI changes
```

- One test: `swift test --filter SceneTests/testXSFHappyPath`. The whole suite faster:
  `swift test --parallel`. Most tests need a Metal device.
- One picture without a window: `swift run mcrysden Assets/ZnS.xsf --export /tmp/zns.png`.
- There is no linter, formatter or code generation step. Keep the build free of warnings.
- The app supports macOS 14 and must build with compilers older than the newest one. Use only Swift 5.10
  syntax and library, and no API newer than the macOS 14 SDK, not even behind `#available`. Keep
  arithmetic on SIMD values in short, typed steps: older compilers give up on long expressions.

## Layout

Six targets in `Package.swift`: `MolEnvParse` (C: parsers and bond search), `SpglibCore` (vendored spglib
2.7.0, do not edit), `MolEnvSpglib` (its façade), `BandSurfaceRaster` (C rasteriser), `MolVisApp` (the
executable `mcrysden`) and `MolVisAppTests`, which lives in `Sources/MolVisAppTests`, not `Tests`.

| Folder in `Sources/MolVisApp` | What belongs there |
|---|---|
| `Application/` | Start-up, command line (`ArgumentParser`, `HeadlessRunner`), menus, command palette, documents, native scripts |
| `Controller/` | `MainWindowController`, one extension per topic; `SceneMirror`, `LiveUpdates`, `Animation/` |
| `Interface/` | Views. `Shell/` is the window around the canvas, `Inspector/` the sidebar, one file per group of sections |
| `Model/` | `Scene` and its parts, camera, framing, bonds, element data |
| `Parsing/` | Format detection, loaders, the bridge to C, `TrajectoryReader` |
| `Rendering/` | Metal renderer, one extension per kind of object; colours, isosurfaces, level of detail |
| `Plots/`, `Electronic/` | 2D plots, all on `PlotFrame`; the band-structure and density-of-states data and analysis behind them |
| `Reciprocal/` | Symmetry, Brillouin zone, canonical k-paths and their export |
| `Analysis/`, `Editing/` | Coordination, hydrogen bonds, diffraction, comparison; changes to a structure |
| `Export/` | Images, vector graphics, animations, structure files, state files, XCrySDen scripts |

How data flows: `ParseFormat` picks a loader, `Parser` returns a `LoadedScene`, `Scene(loaded:)` adds bonds
and symmetry. `MainWindowController` owns the current `Scene` and the live `Camera`. The sidebar edits
`SideBarState`, which `SceneMirror` copies into the scene. The renderer draws whatever scene it is given.

## Rendering

- `Renderer.encode(to:target:viewport:camera:)` is the only render path. The window, all image exports,
  printing, thumbnails and animations differ only in the texture they pass in.
- Lines go through `drawLines`. There a `LineRecorder` collects them for PDF and SVG files, which draw them
  again as vectors where nothing hides them.
- `Model/SceneFraming.swift` decides how a scene is first seen, and `Interface/SceneLabels.swift` places its
  labels, in both cases for the window and for work without one.
- The shader is the `shaderSource` string in `RendererShaders.swift`. `Shaders.metal` is an old copy that
  `Package.swift` excludes: editing it changes nothing.
- `FrameData` must match its Metal declaration byte for byte. A `SIMD3<Float>` takes 16 bytes on both sides.
- GPU buffers are kept between frames in `SceneBuffers`. When a buffer gets a new input, add that input to
  `dropStaleBuffers(old:)`, or the picture goes stale. A test compares a kept renderer with a new one.
- Light directions are relative to the camera, not to the model.
- Graph views are siblings of the Metal canvas. Hiding the canvas must not hide the graph.
- After a change of draw calls or shaders, run the tests once with `MTL_DEBUG_LAYER=1`. A missing buffer is
  silent otherwise, but stops the app when it runs in Xcode.
- Boundary atoms are drawn from a display-only list. They never enter `scene.atoms`, because counts,
  selection, editing and export rely on it.

## State and interface

- Setting a property of `SideBarState` calls `onChange`, and with it `syncFromState()`, at once. When the
  code shows a scene value in the sidebar, use `state.show(_:in:)` inside `holdingSync`, or the change
  comes back as if the user had made it.
- A SwiftUI view that is not needed has to leave the window. Hiding it is not enough: a hidden one can
  still take every mouse event from the view behind it.
- A new control that edits the scene needs a row in `SceneMirror.all`. Without it the control does nothing.
  A test compares the table with the two types.
- What state files, projects and XCrySDen scripts restore is listed once, in `SceneSetting.all`. Without a
  row there a setting is lost on saving. Files of older versions must still open.
- Assign `scene` once per change. Each assignment compares and rebuilds what depends on it.
- Work that can take longer than a frame belongs in a `LatestJob` in `LiveUpdates`: off the main thread,
  delivered on it, and dropped when a newer request exists.
- Number fields accept a decimal comma and always show a point. Never format or read scientific numbers
  with the user's locale.
- Controller tests use `MainWindowController(scene:showWindow:)` with `showWindow: false`. Closing a visible
  window in a test leaves an animation behind that can crash a later test.
- `main.swift` installs the application delegate by hand. With `@main` the headless export can hang,
  because there is no nib or Info.plist.

## Data

- C code returns a `MolEnvScene`. Copy it into Swift values and free it before returning. Never keep a C
  pointer. C errors come from the thread-local `molenv_last_error`.
- A malformed file becomes a `ParseError` that names the file and the reason. It must never trap, hang or
  allocate without limit. Check sizes and counts before using them.
- To add a format: a case in `ParseFormat` with its detection, a loader, and a row in the format table in
  `App+CommandLine.swift`. `.out` is ambiguous and is recognised by content, Quantum Espresso first.
- `ScalarField` stores its values with the first axis running fastest, like data grids in XSF files. In BXSF
  and cube files the third axis runs fastest, so their readers put the values in order.
- Bonds follow XCrySDen: two atoms are bonded within the sum of their covalent radii × 1.05
  (`Scene.defaultBondFactor`). `molenv_bonds.c` finds them in linear time.
- Supercells above `Scene.superCellAtomCap` (500,000 atoms) are refused, and the scene stays as it was.
- `XcrysdenScript` runs XCrySDen's `scripting::` commands. There is no Tcl interpreter: what `TclReader`
  cannot read as fixed values is refused before anything runs.
- XCrySDen is the reference for behaviour. When a result looks odd, check its source before changing ours.

## Tests

- Fixtures are found relative to `#file`, never through the working directory.
- The tests run under other rules than the app. `swift build` marks the app with the macOS 14 SDK, while the
  program that runs the tests has the mark of the current one (`vtool -show-build` shows it), and AppKit and
  SwiftUI act on that mark. After a change of windows, views or input, try the app itself as well.
  Temporary code in it can send mouse and key events with `NSApp.postEvent`.
- `SnapshotTests` compares 200×150 pictures with the PNG files in `Fixtures/golden` and allows small
  differences between GPUs. After an intended change:
  ```bash
  MCRYSDEN_REGENERATE=1 swift test --filter SnapshotTests
  ```
  Look at every changed picture before committing it.
- Prefer a few tests of real behaviour over many of details. A test for a bug must fail without the fix.
- A test writes files only where `temporaryURL(_:)` says. They are removed when the test ends.
- Reading back a file that we wrote ourselves proves little. Check a new or changed output format with the
  program it is for, such as `pw.x` or Ghostscript, or with a reader that is not ours.

## Documentation

- `docs/ROADMAP.md` is the status of every feature. Update it with each change of behaviour.
- `CHANGELOG.md` follows Keep a Changelog, with an entry for every version.
- `docs/SYMMETRY_AND_KPATH.md` is the contract for symmetry and canonical paths.
- `docs/superpowers/specs/` holds the original design. It is older than most of the code.
