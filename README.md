<p align="center"><img alt="" src="assets/icons/256.png" width="128"></p>
<h1 align="center">editz</h1>

<p align="center">A code editor in a window of its own, with the looks of the terminal's Editz.</p>

<p align="center">
  <img alt="version 0.3.4" src="https://img.shields.io/badge/version-0.3.4-blue">
  <img alt="Zig 0.17.1" src="https://img.shields.io/badge/Zig-0.17.1-F7A41D">
  <img alt="Linux" src="https://img.shields.io/badge/platform-Linux-lightgrey">
</p>

```sh
curl -fsSL https://raw.githubusercontent.com/Addonay/editz/main/install.sh | sh
```

That puts the newest release in `~/.local/bin/editz` and adds it to your apps. It needs Linux
on x86_64, Wayland or X11, and Vulkan 1.3. `editz --uninstall` takes it away again.

The editor for the terminal is on the branch [`tui`](https://github.com/Addonay/editz/tree/tui),
with a history of its own. Both do the same; here the window and its text are drawn on the GPU.

## Building

```sh
zig build install-app                 # a fast one, installed like a release
zig build run -- src/main.zig:40     # a file, at a line
zig build run -- some/folder
zig build -Doptimize=fast             # the one to use, 10 MB
zig build -Doptimize=small            # 7.4 MB, and half as much work again while scrolling
zig build -Doptimize=debug            # quick to build, slow to scroll
```

It needs Wayland or X11, Vulkan 1.3, Fontconfig (`fc-match`), FreeType and HarfBuzz. Zig
fetches the packages on the first build. The icon and the desktop entry are in `assets`; after a
change to `editz.png`, the sizes in `assets/icons` have to be made again.

Started from the desktop, it opens the project that you used last. Started in a terminal, it
opens its window and gives the terminal back; what it has to say goes to its log (*Open log* in
the list of commands). `zig build run` stays and shows the log, and so does `--foreground`.
Programs that wait for an editor need `--wait`: `git config core.editor "editz --wait"`.

`editz some/file` opens the file in the window that is there already, without changing its
project. With several windows it is the one that has the file's project, or else the one used last.
When there is no window, the file gets one with the sidebar hidden. `editz -e some/folder`
opens a folder in the window that is there, and `-n` always makes a new one.

Windows open maximized. One that is made smaller is as large as the last one was, or at first
`default_size` in `src/ui/window.zig`.

*Reload* in the list of commands starts Editz again with the same files, for instance after a
build.

## Updates

A copy from a [release](https://github.com/Addonay/editz/releases) looks for a newer one every
hour. It is fetched and put in place in the background, as the bar at the bottom tells; a click
there reloads the window into it. *Check for updates* looks at once, and *Auto Update* in the
settings turns it off. A copy that you built is never replaced: install it again after a build.

To make a release, raise `version` in `build.zig.zon` and push a tag with the same number:

```sh
git tag v0.2.0 && git push origin v0.2.0
```

`.github/workflows/release.yml` builds it with `-Drelease`, which is what lets a copy update
itself.

## Terminal

`Ctrl+J`, or the button at the bottom right, shows a shell below the code and hides it again; it
goes on while it is hidden. The screen is kept by
[libghostty](https://github.com/ghostty-org/ghostty). `+` or `Ctrl+Shift+T` opens another tab
(`` Ctrl+Shift+` `` does so from the code), `Ctrl+PageUp` and `Ctrl+PageDown` go through them, and
`Ctrl+Shift+W` or a middle click closes one. `Ctrl+Shift+5`, or the button at the right of the tabs,
splits the terminal; `Ctrl+Alt` and an arrow goes to the part on that side. A right click on the
button in the status bar moves the panel to the left, the right or the bottom, and its edge can be
dragged.

Other keys go to the shell, but for `Ctrl+Q`, the ones that change the size of text, and those with
Ctrl+Shift: `Ctrl+Shift+C` and `Ctrl+Shift+V` copy and paste. `Shift+PageUp` and the wheel scroll
back. Where a program uses the mouse, hold Shift to mark text.

`Shift+Escape` lets the terminal, or the file you are in, fill the window until you press it again.

The shell, the folder it starts in, environment variables, fonts, the cursor, sizes, history and more
are under *Terminal* in the settings; the command *Terminal settings* goes there. The greeting of
fish is off unless you turn it on. If the folder or the project has a Python environment in `.venv`,
`venv`, `.env` or `env`, new terminals run its activation script; *Detect Virtual Environment* turns
that off.

## The window

There is no title bar. The window's buttons are at the end of the first row, beside the
tabs, and everything that is empty in that row stands for the title bar: drag it to move
the window, double-click it to maximize, and right-click it for the desktop's window menu.
The window resizes at all edges, and its corners are round until it is maximized.

Themes made of glass, such as One Dark Pro Glass, let through what is behind the window.
It is blurred where the desktop has the Wayland protocol `ext-background-effect-v1`, as
GNOME 51 does; elsewhere the window is nearly opaque. Settings, Appearance, *Window Opacity*
sets how much is seen, for any theme.

Code, previews, settings and lists of commands scroll by pixels: a touchpad moves them
along with the fingers and lets them run on, and a wheel glides.

## Keys

`Ctrl+P` or `F1` lists every command with its key, and `Alt+Enter` there changes it. The
commands that you run most are first, also after a restart, and `Up` in the empty field brings back what you
typed before. The
keymap editor, `Ctrl+K` `Ctrl+S`, is a tab with all of them: filter by name, or by pressing
the keys; `Enter` or a double click edits a row, `Ctrl+K` adds one, `Delete` takes one away,
and keys used twice are marked. Only the second key of a pair such as `Ctrl+K` `V` is fixed.

| Keys | What they do |
|---|---|
| `Ctrl+P` | commands |
| `Ctrl+E` / `Ctrl+R` / `Ctrl+G` | open a file / a project / go to line |
| `Alt+,` / `Alt+T` or `Ctrl+K` `T` / `Ctrl+K` `Ctrl+S` | settings / themes / keymap editor |
| `Ctrl+F` / `Ctrl+H` / `F3` | find / replace / next match |
| `Alt+F` or `Ctrl+Shift+F` | search in all files |
| `Ctrl+S` / `Alt+Shift+S` | save / save as |
| `Ctrl+N` / `Ctrl+W` / `Alt+Shift+T` | new / close / reopen tab |
| `Alt+Left`, `Alt+Right` | switch tab |
| `Ctrl+B` / `Alt+B` / `Alt+E` | show sidebar / move it to the other side / focus it |
| `Alt+M` | minimap |
| `Ctrl+K` `M`, or a click on the language in the status bar | change the language of this file |
| `Ctrl+D` / `Alt+Shift+L` | select next / every occurrence |
| `Ctrl+Shift+Up`, `Ctrl+Shift+Down` (or without Shift), `Alt+click` | add a cursor |
| `Alt+Shift+Up`, `Alt+Shift+Down` | duplicate lines up / down |
| `Alt+Up`, `Alt+Down` (or `Ctrl+Alt+Shift`) | move lines |
| `Alt+Shift+K` | delete lines |
| `Ctrl+Enter` / `Ctrl+Shift+Enter` | new line below / above |
| `Alt+Shift+Right`, `Alt+Shift+Left` | select more / less around the cursor |
| `Ctrl+Shift+\` or `Alt+\` with Zeta off | go to the matching bracket |
| `Ctrl+/`, `Ctrl+]`, `Ctrl+[` | comment, indent, outdent |
| `F12` or `Ctrl+click` (what leads somewhere is underlined while you hold `Ctrl`; files and web addresses count too) / `Shift+F12` / `Ctrl+Alt+Left` or `Ctrl+Alt+-` | definition / references / go back |
| `F2` / `Alt+Shift+F` / `Alt+K` | rename symbol / format / documentation |
| `F8`, `Shift+F8` / `Alt+P` / `Alt+Shift+H` | next, previous problem / list problems / inlay hints |
| `Alt+G` / `Alt+C` / `F7` | git panel / changes in this file / next change |
| `Alt+Shift+Z` / `Ctrl+\` | wrap long lines in this file / split right |
| `Ctrl+Shift+[` / `Ctrl+Shift+]` | fold / unfold |
| `Ctrl+'` / `Ctrl+Shift+'`, or a click on the bar beside the change | show the committed text of this change / of all changes in place |
| `Alt+Z` / `Alt+Shift+G` / `Alt+Shift+C` | restore committed text / commit / branches |
| `Ctrl+=`, `Ctrl+-`, `Ctrl+0` (or `Alt`) | code bigger, smaller, the usual size |
| `Ctrl+Shift+=`, `Ctrl+Shift+-`, `Ctrl+Shift+0` | the same for everything in the window |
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

The sidebar also changes sides when you drag the project's row at its top, with `Alt+B`, or in
the settings; drag its edge to resize it. Right-click files, tabs, code, cells and tables for a menu; in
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
(code, diffs, tables, the files in the sidebar, notebook cells and their outputs) also moves sideways: with a
sideways wheel or touchpad, `Shift` and the wheel, or the bar at its bottom. All
scrollbars can be dragged.

The bar beside the code marks the whole file: changes since the last commit at its left,
what matches the search or the selection in the middle, problems at its right, and a line
for the cursor.

## Search in all files

`Ctrl+Shift+F` opens a tab with the bar of the search in one file. It takes the selected
text along and searches while you type. Matches are listed by file, with the lines around
them; `Down` goes into them, `Enter` or a double click opens the file there, `Left` and
`Right` fold a file, and `Escape` goes back to the bar. One button shows two fields for the
files to search and to leave out, with patterns such as `src/**/*.zig, *.md`; files that git
ignores are left out unless the button beside them is on.

`Ctrl+H` adds the field to replace with: `Enter` changes the chosen match and `Ctrl+Enter`
all of them. Files that are not open are saved right away, open ones are edited and wait for you
to save. `Ctrl+Z` in the tab takes the last replacement back, but for files that have changed since.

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

## Log

**Open log** in the command list (`Ctrl+P`) shows what Editz did and what went wrong: files opened
and saved, language servers that start, stop or crash, formatters, git and every warning from the
status bar. The tab follows the file while the cursor is at its end. It is
`~/.local/state/editz-gui/editz.log`; at 1 MB it becomes `editz.log.old` and a new one begins. The
text of your files is not in it, but their paths are, and passwords in addresses are hidden.
Start Editz with `EDITZ_LOG=debug` for more, or `warn`, `error` or `off` for less.

## settings.json

What does not fit into the settings window has a button there, *Edit in settings.json*, which
opens the file at that place. Type `""` in the file, or press `Alt+/` anywhere in it, and Editz lists what can
stand there: names with what they mean, their values, themes, fonts and commands, and one level
deeper what belongs to that level. Resting the mouse on a name explains it. The file may have
comments and trailing commas, and changes in the settings window leave them alone. Saving the
file applies it.

`formatter` says what `Alt+Shift+F` does, and saving when `format_on_save` is on. `languages`
sets the same for one language, and its indentation:

```jsonc
{
    "formatter": "auto",                 // the language server; also "prettier" or "none"
    "languages": {
        "Python": {
            "format_on_save": true,
            "tab_size": 4,
            "formatter": [               // several, one after another
                { "code_action": "source.organizeImports" },
                { "language_server": "ruff" }
            ]
        },
        "Zig": {
            "formatter": { "external": { "command": "zig", "arguments": ["fmt", "--stdin"] } }
        }
    }
}
```

A program gets the text on its standard input, writes the new text to its standard output, and
`{buffer_path}` in its arguments stands for the file. Prettier is the project's own from
`node_modules`, or else the one on the `PATH`. When formatting on save fails or takes longer than five
seconds, the file is saved as it is and the status bar says why.

## Following a changed name

Change a name in the code and Editz offers to change it in the rest of the file.
All the places in sight show the old name struck through and the new one after
it, with the next one brighter than the others. `Tab` changes that one and moves
on. If it is out of sight, `Tab` goes there first. Each change is its own undo step.

| Keys | What they do |
|---|---|
| `Tab` | Change the next place, or go there if it is out of sight |
| `Shift+Tab` | Skip this place |
| `Alt+L` | The same as `Tab`, also while the completion list is open |
| `Escape` | Stop |

This works without Zed or an account, and nothing leaves the machine. If a
language server had time to answer before the edit, only the uses it found are
offered. Otherwise it is every place in the file with the same name, outside of
strings and comments. Swapping one existing variable for another offers nothing,
unless it is done where the old name first appears. Any other edit ends it.
`F2` still renames everywhere at once.

Turn it off with **Languages & Tools → Edit predictions → Follow a changed name**.

## Zeta edit predictions

Click the Zeta icon at the right of the status bar, or press `Ctrl+P` and choose **Sign in to Zed
for Zeta**. Sign-in opens your browser and enables the Zed provider in Editz.
The menu shows your prediction usage or why your account cannot use the service.
Hosted predictions start off disabled. Ordinary language-server suggestions work
independently.

| Keys | What they do |
|---|---|
| `Ctrl+Alt+Shift+I` | Open the Zeta menu |
| `Ctrl+Alt+Shift+E` | Toggle automatic predictions in this buffer |
| `Alt+\` | Ask for a prediction with the Zed provider enabled |
| `Tab` | Accept a visible eager prediction when a completion list or snippet does not need Tab |
| `Alt+L` or `Alt+Tab` | Accept the prediction, including while the completion list is open |
| `Alt+K` / `Alt+J` | Accept the next word / line of an insertion at the cursor |
| `Escape` | Dismiss the prediction |

With the provider off, `Alt+\` goes to the matching bracket. `Ctrl+Shift+\` always
does that. `Alt+K` shows documentation when there is no prediction. For a
replacement or deletion, the partial keys take the whole edit. Small
changes stand inside of the line, word by word. When one reply changes several
places they are all shown, and each `Tab` takes the next without asking Zed
again. If the next one is out of sight, accepting first jumps there so you can
inspect it. Accept again to apply it. `Ctrl+Z` undoes each acceptance.

**Languages & Tools → Edit predictions** controls the provider, automatic
requests, delay, preview mode, status button and **Disable AI**. In subtle mode,
hold `Alt` to preview, or use
**Predict edit at cursor**. Turning off automatic predictions leaves manual
requests available. The menu can override automatic requests for a language or
the current buffer. Buffer overrides last until the file is closed.

**What leaves the machine.** With the provider enabled and an eligible Zed
account, Editz can send the project-relative path, code around the cursor,
up to ten recent edit diffs, nearby diagnostics and definitions from project
files to Zed. The definitions are those of names near the cursor, as a language
server finds them, and come from files that are not open too, up to 24 KB in all
for a request. With Git support on,
files that Git ignores are only used while they are open. Turn off
**Read files that are not open** in the settings to use open files only. In a notebook's cell view the active excerpt is
the edited cell. Zeta also reports accepts and rejections with request IDs,
model version and timing. Requests set `can_collect_data` and
`in_open_source_repo` to false and omit the repository URL. The menu links to
[Zed's privacy policy](https://zed.dev/docs/ai/privacy-and-security).
**Clear Zeta edit history** discards the local history. Switching projects,
turning predictions off or signing out also clears it.

The built-in exclusions cover `.env*`, `.dev.vars`, `secrets.yml`, PEM, key,
certificate and CRT files, project Zed settings, Zed and Zeb settings and
keymaps, and Editz settings. Files outside the project are excluded. In
`settings.json` you can extend the exclusions and set language overrides.

```json
{
    "prediction_disabled_globs": ["private/**", "**/*.secret", "~/work/internal/**"],
    "edit_predictions_disabled_in": ["comment", "string"],
    "prediction_languages": {"Markdown": false, "Zig": true}
}
```

Patterns support `*` and `?` within a path component and `**` across directories.
Use project-relative, absolute or `~/` paths. Scope rules suppress requests
when the cursor is in that scope. They do not redact nearby strings or comments
from an otherwise eligible excerpt. Use file exclusions for sensitive content.

Choose **Eager** or **Subtle** in the Zeta menu with a click or the left and
right arrows. Changes appear immediately. Click outside or press Escape to close.

The Zig client runs in a separate Editz process. It uses the system commands
`curl`, `zstd`, `openssl` and `xdg-open`. Zeta needs no Python runtime. With `secret-tool`
and an unlocked desktop keyring it remembers the account in an Editz-only
entry. Otherwise sign-in lasts for the session. These tools are optional for
the rest of the editor.

Run `python3 -B tests/zeta_cloud.py` for offline protocol and loopback sign-in
tests. `python3 -B tests/zeta_editor.py` builds a temporary copy with a simulated
service, then drives the window and checks the files it saves.
`python3 -B tests/rename_editor.py` does the same for following a changed name.

## Tables and notebooks

CSV and TSV files open as tables. Type to replace a cell, `Enter` to edit it. Each line
is a row, so cells that go on over several lines can only be edited in the text view (`Alt+V`).

Notebooks open as cells. `Shift+Enter` runs a cell and goes on, `Ctrl+Enter` or `Alt+Enter`
stays, and so does the button beside it. `Enter` edits, `Escape` leaves the cell, and then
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
`~/.config/editz-gui/settings.json`, which holds only what differs from the
defaults. You can also edit that file; editz picks it up when you save. The first
start copies the settings of the terminal's Editz, but for the sizes of its text; the
terminal's own file is never changed.

`Alt+T`, or *Change theme* in the list of commands, lists the themes and shows each while you
move through them; `Enter` keeps it and `Escape` goes back. The icon theme has such a list too. With *Theme Mode* on
Dynamic there is one theme for light and one for dark, and the desktop can choose between them.

The default theme is One Dark Pro Glass, with colours from
[one-dark-pro-max](https://github.com/kussumma/one-dark-pro-max). Installed Zed
themes are listed too, and theme files in Zed's format can go in
`~/.config/editz-gui/themes/`; those in `~/.config/editz/themes/` are read as well. Single colours can be changed under Appearance, Colours and
are remembered per theme.

Fonts, their sizes and weights, the line height and the icon theme follow your
Zed settings, if there are any, until you choose others. The code font is for code; the
UI font is for everything else, from the sidebar and tabs to the documentation of a symbol.
Emoji and scripts that they lack come from the other fonts on your system, in Fontconfig's order.
Arabic, Hebrew and the like are joined and read from right to left, each stretch on its own.

`Ctrl+R` lists recent projects, then the folders next to them. Type a path that
starts with `~` or `/` to go anywhere; `Tab` steps into a folder. Each project's
open files come back with it (in `~/.local/state/editz-gui/projects.json`).

## Large files

Files over 32 MB are mapped, not read. Edits live in a copy-on-write piece tree,
so undo is keeping an old root, and lines are counted by background threads.
Saving writes a snapshot to a temporary file in the background and renames it,
so you can keep typing.

If the editor is told to quit (SIGTERM) or the desktop goes away, unsaved work goes to
`~/.local/state/editz-gui/rescued/`.

## Where things are

| Folder in `src/` | What is in it |
|---|---|
| `ui/` | the editor itself: commands, keys, mouse, views, the sidebar, pickers, menus |
| `window/` | the native window: its frame, blur, input, and what is shown on the GPU |
| `screen/` | cells and keys, drawing, fonts, icons and themes |
| `text/` | text, cursors, undo, folding, searching, saving |
| `syntax/` | colours, with a file for each language in `languages/` |
| `lsp/` | language servers: errors, completions, documentation, jumps |
| `zeta/` | Zed sign-in, prediction context, edit previews and acceptance |
| `git/` | what git knows, and how it is shown |
| `project/` | the files of a project, recent projects, running code |
| `preview/` | Markdown, HTML, PDF, pictures and tables |
| `notebook/` | Jupyter notebooks and their Python process |
| `settings/` | settings and their window |

`App` in `ui/ui.zig` and `Doc` in `text/doc.zig` take in functions from the files around them;
the list is at the end of each.

The window comes from [zer0](build.zig.zon), which also renders the scene. zafi lays out its
buttons, gpu presents the scene with Vulkan, wuffz reads pictures, and zvg draws icons and SVG files.
The editor fills cells of text and pictures at depths around them (`window/screen.zig`).

## Tests

```sh
zig build test
zig build run -- --smoke src/main.zig    # draws three frames and quits
python3 -B tests/gui.py                  # the window, keyboard, mouse and clipboard
```

The Python tests, also those of Zeta and changed names above, need Xvfb, `xdotool`,
ImageMagick and Mesa's software Vulkan driver. They use temporary folders and an X server
of their own.

## Not there

Tree-sitter, debugging, staging parts of a file, rows of a table that go on
over several lines, scripts and widgets in notebook output, notebook kernels other
than Python, and sorting tables.
