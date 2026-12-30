# Editz

A native Linux code editor with the look of the terminal Editz. The `gui`
branch has its own history and implementation. The terminal editor lives on
`main`.

## Run

Use Zig 0.17.1, a Wayland or X11 desktop, Vulkan 1.3, Fontconfig
(`fc-match`), FreeType and HarfBuzz. Zig fetches the pinned packages on
the first build.

```sh
zig build run -- src/main.zig build.zig
zig-out/bin/editz ~/project ~/project/src/main.zig:24:5
```

A folder sets the project root. File paths are relative to the working
directory. Line and column numbers start at one. With no arguments the
editor opens the current folder. Start typing to find a file.

The starting layout follows the One Dark Pro Glass setup of the terminal
editor, with the tree on the right, 24 px code and 27 px tab and status
rows. Fontconfig looks for Iosevka Nerd Font Mono and Iosevka Nerd Font,
then falls back to monospace. Editz uses Zed's Catppuccin Zig icons if
installed and includes its own SVG fallbacks.

## Editing

| Keys | Action |
| --- | --- |
| Ctrl+P or F1 | Search commands |
| Ctrl+E or Ctrl+O | Find a file or enter a path |
| Ctrl+N, Ctrl+S, Ctrl+Shift+S | New, save, save as |
| Ctrl+W, Ctrl+Q | Close a tab, quit |
| Ctrl+Tab, Ctrl+Shift+Tab | Next or previous tab |
| Ctrl+Z, Ctrl+Y | Undo, redo |
| Ctrl+A, Ctrl+C, Ctrl+X, Ctrl+V | Select all, copy, cut, paste |
| Ctrl+F, Ctrl+H | Find, find and replace |
| Ctrl+G | Go to a line |
| Ctrl+B, Alt+B | Toggle the sidebar, move it to the other side |
| Ctrl+, or Alt+, | Open view settings |
| Ctrl+=, Ctrl+-, Ctrl+0 | Zoom in, zoom out, reset code size |
| F5 | Refresh the file tree |

In the search bar, Enter and Shift+Enter step through literal matches.
Tab switches between search and replacement. In the replacement field
Enter replaces one match and Ctrl+Enter replaces all in one undo step.
Escape returns to editing.

Click a folder to expand it. Drag the sidebar edge to resize it. Double-click
a word or triple-click a line to select it. Shift+wheel scrolls horizontally.
A dot marks each modified tab. Closing a
modified file offers Save, Discard and Cancel.

## Scope

This version supports UTF-8 text files up to 16 MiB. It preserves uniform
CRLF line endings. Saving uses an atomic replacement and checks for external
edits. Save As requires a new destination when changing paths. The file
picker scans up to 20,000 files and skips common generated directories.
Highlighting is line-based. View settings last for the window session.

The GUI does not yet have the terminal edition's language servers, Git
panel, Zeta, splits, notebook and table editing, previews or large-file
engine.

## Implementation and tests

zer0 provides native windows, input, the editable text fields and the scene
renderer. zafi lays out the editor, tabs, sidebar and status row. cozmic
handles text shaping and grapheme boundaries. gpu presents the Vulkan
swapchain and zvg rasterizes SVG icons into a shared texture.

```sh
zig build test
zig build run -- --smoke src/main.zig
zig build
python3 -B tests/gui.py
```

The smoke check presents three frames and exits. The window test runs on a
private X11 display and uses temporary files. It needs Python 3, Xvfb,
`xvfb-run`, `xdotool` and Mesa's software Vulkan driver.
