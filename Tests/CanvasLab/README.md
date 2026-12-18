# Canvas Lab

A disposable macOS experiment with native Swallow notes and ink. Run from the Swallow repository after preparing the normal build dependencies.

```sh
d=$(sh Tests/CanvasLab/build.sh)
python3 Tests/CanvasLab/replay.py "$d"
"$d/Swallow Canvas Lab.app/Contents/MacOS/CanvasLab" --smoke
```

Open Swallow Canvas Lab.app inside that build directory. Shift-drag a label on the second sheet. Its outline and connectors follow. The arrows beside the sheet name switch between examples. Close with Escape when finished. Keep the bundle beside experiment.plist. Offline commands and the standalone window take turns using the same disposable document. The live process below owns its window and document together.

```sh
"$d/lab" <<'JSON'
[{"op":"read"},{"op":"move","id":"settings","x":799,"y":464},{"op":"render","name":"after"},{"op":"undo"}]
JSON
```

The input is one JSON array. Output has one result per line. A command can include the revision returned from read. A stale revision rejects only that command. Undo history is local to one process. Positions are label origins in Canvas points, increasing right and down. The native renderer fits the selection to each PNG.

See cases.json for complete examples. New and open address sheets by name. Draw accepts notes, ink paths, boxes and directed edges. Arrange lays out the graph around fixed notes and strokes. Rewrite updates box text and lays out the graph again. Move sets an explicit position. Drag injects Shift-drag mouse events into the actual Canvas view. Reopen flushes the test archive and reloads it. Only use synthetic lab sheets.

The lab compiles the app’s Canvas model, placement engine and drag handler alongside an isolated test client. The command-line tool checks box collisions, but manual drags can overlap objects. Free strokes can intersect. Dense arrows can still cross. Deleting a node removes its outline and connected edges. Free ink and separately erased outlines do not follow the same rules. This is a local single-writer experiment with a private process pipe. There is no installed integration or per-agent permission system.

## Mixed sheets

Use a fresh build directory for each fixture. For the live mixed-sheet demo, run these two commands from the repository root.

```sh
d=$(sh Tests/CanvasLab/build.sh)
python3 Tests/CanvasLab/mixed.py "$d"
```

Open the standalone app inside that directory to explore the saved result. The demo uses a disposable window and native editing events. Its fixture-only actions simulate a person drawing, moving, typing and deleting. The standalone app does not open a pipe to external agents.

A local client can start `"$d/lab" --live` and exchange one JSON object per line over stdin and stdout. Read the ready response first. Closing stdin dismisses the window. Only use the lab with synthetic content. The simulator flag is for the test runner only.

- `read` returns the current sheet, item positions, text, stroke coordinates, warnings and a revision. File paths and URL text are omitted from structured data. Rendered views can still contain visible labels and pictures.
- `render` writes a named PNG of the entire active sheet inside the lab directory.
- `beside` takes the current revision, an anchors array of existing item IDs, new nodes and their edges. It looks for a clear rectangle in the viewport. It refuses to crowd existing work. One Undo removes the group.
- `tidy` takes a fresh revision. It can move untouched boxes in the most recent contribution while keeping manually edited and dragged boxes fixed. The repair is explicit. User moves can temporarily overlap elements. Check warnings and inspect the render before accepting the result.

The live window rejects stale writes and requests during text entry or an active gesture. It serializes tool requests on the native UI thread. Only one live client is supported. Use `legacy.py` with the lab executable and a synthetic two-sheet test archive from the standard CanvasChecks suite to verify a pre-existing archive by value.
