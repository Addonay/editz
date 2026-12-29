<h1 align="center">editz</h1>

<p align="center">A text editor for the terminal, with the looks of a desktop app.</p>

<p align="center">
  <img alt="version 0.0.1" src="https://img.shields.io/badge/version-0.0.1-blue">
  <img alt="Zig 0.17.1" src="https://img.shields.io/badge/Zig-0.17.1-F7A41D">
  <img alt="Linux" src="https://img.shields.io/badge/platform-Linux-lightgrey">
  <img alt="no dependencies" src="https://img.shields.io/badge/dependencies-none-brightgreen">
</p>

The code is ordinary terminal text in your own font; panels, highlights, the minimap
and shadows are images drawn under it with the kitty graphics protocol. Terminals
without that protocol get the same layout in plain cells (`--no-graphics` forces it).

```sh
zig build run -- src/main.zig:40     # a file, at a line
zig build run -- some/folder
zig build test
zig build -Doptimize=ReleaseFast     # uses LLVM, see below
```

Release builds use LLVM, as Zig does by default: the self-hosted backend's output was
10 to 70 times slower on a 4 GB file. They leave out debug information, which would
make them 19 MB instead of 3.3.

## Keys

`Ctrl+P` or `F1` lists every command with its key. All of them can be changed
under Settings, Keymap.

| Keys | What they do |
|---|---|
| `Ctrl+P` | commands |
| `Ctrl+E` / `Ctrl+R` / `Ctrl+G` | open a file / a project / go to line |
| `Alt+,` / `Alt+T` | settings / themes |
| `Ctrl+F` / `Ctrl+H` / `F3` | find / replace / next match |
| `Alt+F` | search in all files |
| `Ctrl+S` / `Alt+Shift+S` | save / save as |
| `Ctrl+N` / `Ctrl+W` / `Alt+Shift+T` | new / close / reopen tab |
| `Alt+Left`, `Alt+Right` | switch tab |
| `Ctrl+B` / `Alt+B` / `Alt+E` | show sidebar / move it to the other side / focus it |
| `Alt+M` | minimap |
| `Ctrl+D` / `Alt+Shift+L` | select next / every occurrence |
| `Ctrl+Shift+Up`, `Ctrl+Shift+Down` (or without Shift), `Alt+click` | add a cursor |
| `Alt+Shift+Up`, `Alt+Shift+Down` | duplicate lines up / down |
| `Alt+Up`, `Alt+Down` (or `Ctrl+Alt+Shift`) | move lines |
| `Alt+Shift+K` | delete lines |
| `Ctrl+Enter` / `Ctrl+Shift+Enter` | new line below / above |
| `Alt+Shift+Right`, `Alt+Shift+Left` | select more / less around the cursor |
| `Alt+\` | go to the matching bracket |
| `Ctrl+/`, `Ctrl+]`, `Ctrl+[` | comment, indent, outdent |
| `F12` or `Ctrl+click` / `Shift+F12` / `Ctrl+Alt+Left` | definition / references / go back |
| `F2` / `Alt+Shift+F` / `Alt+K` | rename symbol / format / documentation |
| `F8`, `Shift+F8` / `Alt+P` / `Alt+Shift+H` | next, previous problem / list problems / inlay hints |
| `Alt+G` / `Alt+C` / `F7` | git panel / changes in this file / next change |
| `Alt+Shift+Z` / `Ctrl+\` | wrap long lines in this file / split right |
| `Ctrl+Shift+[` / `Ctrl+Shift+]` | fold / unfold |
| `Alt+Z` / `Alt+Shift+G` / `Alt+Shift+C` | restore committed text / commit / branches |
| `Alt+=`, `Alt+-`, `Alt+0` | code bigger, smaller, the terminal's size |
| `Alt`+drag, or drag with the middle button | select a block, with a cursor on each line |
| `Alt+N` / `Alt+Shift+N` | new file / folder in the sidebar's folder |
| `Alt+/` / `Alt+Shift+/` / `Ctrl+.` | suggestions / parameters / code actions |
| `Ctrl+Space` / `Ctrl+Shift+Space` / `Alt+R` | run this file / the project / show the output |
| `Alt+O` (or `Ctrl+Shift+O`) / `Ctrl+T` | go to a symbol in the file / in the project |
| ``Ctrl+` `` or `Ctrl+Tab` | recent tabs; letting go of `Ctrl` chooses |
| `Ctrl+Shift+V` or `Alt+Shift+V` | preview Markdown, HTML and pictures, and back |
| `Ctrl+K` `V` | the preview beside the text; both scroll together |
| `Alt+V` | a table or notebook as text, and back |

One click on a file in the sidebar shows it and keeps the keyboard in the sidebar,
where a ring marks the row; a double click, `Enter`, or a click in the code goes
into the file.

With the sidebar focused, `Ctrl+N` names a new file right there, in the selected
folder, or in the project's own folder when nothing is selected; end the name with `/` for a folder. Anywhere else it opens an untitled
file.

The sidebar also changes sides when you drag the project's row at its top or use its button in the
status bar; drag its edge to resize it. Right-click files, tabs, code, cells and tables for a menu; in
the sidebar `F2` renames and `Delete` moves to the trash.

Drag a file or folder onto another folder to move it; a closed folder opens when you wait over it.
Moving and renaming also update the imports that lead there, and the moved file's own: paths in
JavaScript, TypeScript, CSS, HTML, Vue, Svelte, Astro, Markdown, Zig and C, names from the `paths` of a
`tsconfig.json`, and Python modules. Open files that were saved are saved again; those with unsaved
changes are only edited. `Ctrl+Z` in the sidebar takes a move back, and a setting turns the updates off.

Without an open file, a view shows how the project is doing: its branch and last commit, the
commits of the last year, the files you looked at last and what is not committed yet. `1` to
`5` open a recent file where you left it, the arrows and `Enter` choose any row, and typing
anything else looks for a file.

## Splits and folding

Drag a tab or a file from the sidebar to an edge of the editor to split it there, or
use the split commands in the list. The same file can be open on both sides, with its
own cursors, folds and place in each. Drag the line between two parts to resize them.

The arrows beside the line numbers fold a block; `⋯` opens it again. A click on a file
in the sidebar opens it in a tab with an italic name that the next one takes over; editing it
or a double click keeps it.

Every view scrolls with the wheel or a touchpad. What is wider than its place
(code, diffs, tables, notebook cells and their outputs) also moves sideways: with a
sideways wheel or touchpad, `Shift` and the wheel, or the bar at its bottom. All
scrollbars can be dragged.

## Git history, stashes and amending

"History of this file" in the command palette, or in the menu of a file or tab, lists the commits that
changed it, also from before it was renamed. `Enter` shows what a commit did to it, and `Escape` then the
whole text of that version. "Stash all changes" puts everything aside, new files too; "List stashes"
brings them back, looks at them or deletes them. The `Amend` button beside the commit button changes the
last commit: its message, and whatever is staged.

## Running

`Ctrl+Space` runs Zig, Rust, JavaScript, TypeScript, Python, Go and shell files;
`Ctrl+Shift+Space` does `zig build run` or `cargo run`. Files with changes that
belong to the program are saved first, notes and Markdown are not, and nothing runs when saving
fails. Places in the output, such as `main.zig:3:6`, can be clicked. In files that
cannot run, both keys show suggestions and parameters.

## Language servers

zls, rust-analyzer, clangd, gopls, vtsls, ty with ruff for Python, and others start by
themselves when they are on the `PATH` or were installed by Zed. The bolt in the
status bar shows what runs, with its log and buttons to restart and stop it. They
work in notebook cells too.

Packages that you install, and files that other programs change, reach the Python
servers by themselves within a few seconds.

## Tables and notebooks

CSV and TSV files open as tables. Type to replace a cell, `Enter` to edit it. Each line
is a row, so cells that go on over several lines can only be edited in the text view (`Alt+V`).

Notebooks open as cells. `Shift+Enter` runs a cell and goes on, `Alt+Enter` stays
(Ghostty keeps `Ctrl+Enter`), and so does the button beside it. `Enter` edits, `Escape` leaves the cell, and then
`a` and `b` add one above or below. Python starts with
the notebook and runs directly, without Jupyter: from
`.venv` or `venv` in the project, then `$VIRTUAL_ENV`, then `python3`. Cells that
were not touched keep their exact text in the file.

HTML output shows its text, lists and tables, without styles or scripts.

## Syntax colours

The colours come from editz itself, with no library. Every language is a small file in
`src/syntax/languages/`; to add one, write its file and name it in `src/syntax/syntax.zig`.
Zig, Rust, C and C++, Python, JavaScript and TypeScript with JSX, HTML, CSS, Svelte, JSON,
TOML, YAML, shell and Markdown are read with care: strings with code inside, regular
expressions, tags in code, texts over many lines. Go, SQL, Lua, Java, Ruby, Vue, Astro and some
others get words, strings, numbers and comments. A block of code in Markdown has the colours of
its own language.

## Previews

Markdown is read by the rules of CommonMark (`src/preview/markdown.zig`), with GitHub's tables, task
lists, alerts (`> [!NOTE]`) and footnotes, and `==marked==` text. Equations are shown as they
are written.

A preview opens at the line where you were, and `Escape` goes back to the text at what you were
reading. Drag to select, double-click for a word, click three times for a paragraph, and `Ctrl+C`
copies. `Ctrl+F` searches the page. Long lines of code scroll sideways, with `Shift` and the wheel
or the bar below them, and the button in the corner copies all of the code.

`Ctrl+K` `V` shows the preview to the right of the text. It changes as you type, and each side
follows when you scroll the other. The same keys close it.

PDF files show all their pages below each other. The arrows left and right go from page to
page, `Alt+=`, `Alt+-` and `Alt+0` (or `Ctrl` and the wheel) zoom, and `Alt+Shift+0`
fits the width again. They are drawn by `pdftoppm` and
`pdfinfo` (poppler-utils), and read again when the file changes.

SVG, JPEG, WebP, GIF and other pictures are turned into PNG by ImageMagick
(`magick`); without it only PNG and plain SVG files show. Pictures and badges
from the web are loaded by `curl` when a preview shows them, without cookies or anything
about you or the page; their servers still see your address, as with a browser. Turn off "Load pictures from the web" in the settings
to see their descriptions instead. Notebooks never load them. Pages that name another picture for a dark
background get the one that fits the theme.

## Settings and themes

Changes in the settings window take effect at once and are kept in
`~/.config/editz/settings.json`, which holds only what differs from the
defaults. You can also edit that file; editz picks it up when you save.

The default theme is One Dark Pro Glass, with colours from
[one-dark-pro-max](https://github.com/kussumma/one-dark-pro-max). Installed Zed
themes are listed too, and theme files in Zed's format can go in
`~/.config/editz/themes/`. Single colours can be changed on the Colours page and
are remembered per theme.

The theme sets the terminal's background colour while editz runs, so the
terminal's transparency and blur still apply.

Fonts, their sizes and weights, the line height and the icon theme follow your
Zed settings, if there are any, until you choose others. Without them, code uses the terminal's font and size until you choose others.
In a font of its own it is drawn
as images, one per line, with the ligatures of the font (the setting "Ligatures" turns them off); this needs a terminal on the same
machine.

`Ctrl+R` lists recent projects, then the folders next to them. Type a path that
starts with `~` or `/` to go anywhere; `Tab` steps into a folder. Each project's
open files come back with it (in `~/.local/state/editz/projects.json`).

Ghostty pastes with `Ctrl+Shift+V`. To preview with it here, add
`keybind = ctrl+shift+v=unbind` to its config, or use `Alt+Shift+V`.

Ghostty keeps some of these keys for itself. To use them here, add to its config

```
keybind = ctrl+shift+arrow_up=unbind
keybind = ctrl+shift+arrow_down=unbind
keybind = ctrl+enter=unbind
keybind = ctrl+shift+enter=unbind
keybind = ctrl+tab=unbind
keybind = ctrl+shift+tab=unbind
keybind = ctrl+shift+o=unbind
```

Ghostty uses `Shift+Home` and `Shift+End` itself. To select with them here, add
`keybind = shift+home=unbind` and `keybind = shift+end=unbind` to its config.

## Large files

Files over 32 MB are mapped, not read. Edits live in a copy-on-write piece tree,
so undo is keeping an old root, and lines are counted by background threads.
Saving writes a snapshot to a temporary file in the background and renames it,
so you can keep typing.

If the editor is told to quit (SIGTERM, closed terminal), unsaved work goes to
`~/.local/state/editz/rescued/`.

## Where things are

| Folder in `src/` | What is in it |
|---|---|
| `ui/` | the editor itself: commands, keys, mouse, views, the sidebar, pickers, menus |
| `screen/` | the terminal, drawing, fonts, icons and themes |
| `text/` | text, cursors, undo, folding, searching, saving |
| `syntax/` | colours, with a file for each language in `languages/` |
| `lsp/` | language servers: errors, completions, documentation, jumps |
| `git/` | what git knows, and how it is shown |
| `project/` | the files of a project, recent projects, running code |
| `preview/` | Markdown, HTML, PDF, pictures and tables |
| `notebook/` | Jupyter notebooks and their Python process |
| `settings/` | settings and their window |

`App` in `ui/ui.zig` and `Doc` in `text/doc.zig` take in functions from the files around them;
the list is at the end of each.

## Not there

Tree-sitter, a terminal, debugging, staging parts of a file, rows of a table that go on
over several lines, scripts and widgets in notebook output, notebook kernels other
than Python, and sorting tables.
