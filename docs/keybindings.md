# Keybindings

Every key the app acts on, and every key it leaves to the terminal. The app
owns only ⌘ chords; every other key goes to the focused pane's pty, unless
the new-pane form, the overview or the pane's find bar is open. Both CLIs are driven from the keyboard —
Claude Code uses Esc, Esc Esc, Tab, ⇧Tab, Ctrl+A/B/C/D/J/K/R/T/V/W and
⌥B/F/D/Y/P; Codex uses Esc, ⇧Tab, most Ctrl letters, Ctrl+/ and Ctrl+] — so a
binding without ⌘ would take a key away from them.

Every chord is a menu-bar item (ply, File, Edit, View, Pane, Window), built in
`menuBar` in `macos/Sources/PlyUI/App.swift`; the items act on the model in
`AppModel.swift`. The open find bar's search field takes the keys without ⌘
(`FindBar` in `Views.swift`), as do the new-pane form (`NewPane.swift`) and the
overview (`Panels.swift`); the account menu is AppKit's own, with its own keys.

## Global

These run from anywhere in the window. While the new-pane form or the overview is open, only the chords their sections name do.

| Keys | What it does |
|---|---|
| ⌘N | Opens the new-pane form in the place the pane will have: on this screen, else on the folder's next screen with room, else on a new one. Pick another folder in it, and the pane opens on that folder's screen. |
| ⌘T | Opens the new-pane form for a pane on a screen of its own. |
| ⌘E | Shows every pane at once, or goes back (see **The overview**). |
| ⌘J | Focuses the pane that has waited longest for you (`waiting_permission` or `waiting_input`), then the one that finished longest ago while you were elsewhere, each once; after the last it returns to the pane you started from, unless you went elsewhere by hand on the way. The bar's pill does the same and says "Back to 1.1" when that is next. |
| ⌘Y / ⌘. | Answers Yes / No to the permission dialog of the focused pane, else to the one the answer card shows (see **The answer card**). |
| ⌘L | Goes to the line where you stopped reading this pane, and from there back to the live screen (`docs/terminal.md`, **Where you stopped reading**). |
| ⌘1 – ⌘9 | Goes to folder n, if there is one, at the screen last shown there. A second digit within 1.1 s, with ⌘ still down, focuses that pane of the folder: ⌘3 7 is pane 3.7. A digit with no such pane does nothing, and panes past the ninth have no digit. |
| ⌘ held for 0.35 s | Shows the keys: the digits of every folder and pane in the bar, and the arrow on each pane ⌘ with an arrow goes to. |
| ⌘[ / ⌘] | Previous / next pane in this tab, wrapping. |
| ⌘← / ⌘→ / ⌘↑ / ⌘↓ | Focuses the spatially adjacent pane (Ruling R58): in columns ←/→ move and ↑/↓ do nothing; in the four-pane quadrants ←/→ move within the row and ↑/↓ within the column. ↑/↓ with no pane that way go to the folder's screen above or below. No wrap-around. While a pane is grown, all four go through the screen's panes in order, and the next one grows. |
| ⌘⇧[ / ⌘⇧] | Previous / next folder, wrapping. |
| ⌘⏎ | Grows the focused pane, or shrinks it again. The screen's other panes stand beside it as 52 pt strips with their address, name and state, written downwards; a click on one grows that pane. Only the grown pane changes its size. It is saved with the layout, and a lone pane does not grow. |
| ⌘= / ⌘- / ⌘0 | The terminals' text size up or down by 1 pt within 9.5–24.5, or back to 12.5. The chrome keeps the system size. The app starts at the stored `font_size` and does not store a change. |
| ⌘C | Copies the focused pane's selection. With no selection it does nothing, and it never sends ^C. |
| ⌘V | Pastes the pasteboard's text into the focused pane as one PASTE (bracketed when the program enabled bracketed paste); an image on the pasteboard is saved and its path typed (`docs/terminal.md`, **Dropped files**). |
| ⌘F | Opens the find bar over the focused pane's scrollback, or puts the cursor back in it. |
| ⌘⇧W | Closes the focused pane without asking. It leaves the screen at once and its process runs on for 8 s, while a line at the bottom offers it back; then `pane.close {kill:true}` stops it. Quitting ply, or a new pane that needs its place, closes it at once. A tab whose last pane closes is deleted. |
| ⌘Z | Brings the pane closed last back to its place, and then the one before it. While text is being typed it undoes typing instead. |
| ⌘R | Updates Claude Code and Codex: every pane, on any screen, that runs an older version than the one installed restarts on it in its place and resumes its conversation; an empty pane starts empty again. A pane that is busy, has work in the background or holds unsent text is not interrupted and follows by itself once that is over. A line at the bottom says how many update now and how many wait. Starting ply does the same. |
| ⌘⇧A | Opens the account menu under the top bar: each CLI's current account (checked), "Switch to …" for each Claude account signed in to before, "Sign In to Another Claude Account…" and "Sign In to Another Codex Account…"; while a sign-in is open, "Go to the … Sign-in" instead. The top bar's account button opens the same menu. When plyd could read neither sign-in it only says so. |

## Window

The standard menu items:

| Keys | What it does |
|---|---|
| ⌘Q | Quits the app. plyd and every session keep running. |
| ⌘H / ⌥⌘H | Hides ply / the other apps. |
| ⌘M | Minimizes the window. |
| ⌘W | Closes the window; closing the last one quits the app. Sessions keep running. |
| ⌃⌘F | Enters or leaves full screen. |

There is no key to resume a lost pane, open settings or show the plan usage:
plyd offers `pane.resume`, `settings.set` and `usage.get`, and the app does not
offer them yet.

## The mouse

- **Folders and panes.** Every pane is on a screen of the folder it works in. An
  agent that moved to another project takes its pane there once its turn is over;
  one you are looking at stays until you go to another screen. When you move it
  yourself with `/cd`, it goes there at once and you with it. The bar's folders stand in the order of their paths, as
  Finder sorts names and a parent before what is in it, whatever order they were
  opened in; a sign-in comes last. A folder keeps the path its first pane had when
  it came to it, while a folder
  opened between others moves the ones after it on by a digit. A folder's own panes stay in
  the order of its screens, a new one last on its screen. A click on a folder's name in the bar goes to it, a
  click on one of its cells focuses that pane, and "+N", for the folder's other
  panes, opens the overview; the `+` after the folders does what ⌘T does. A click in a pane
  focuses it, and a double click on a pane's header grows or shrinks it. Dragging the top bar's empty space
  moves the window, and a double click there does what a title bar's does. A
  click on a header's "↑ N lines" returns the view to the live screen, and one on
  "+N lines ⌘L" goes to where you stopped reading.
- **Selection.** Dragging with the primary button selects by cell; a double
  click selects a word, a triple click the line; ⇧-click extends. A click
  without a drag clears the selection, and so does typing into the pane.
  While the program reports the mouse, clicks and drags go to it; ⇧ selects
  anyway. Otherwise a right click opens Copy, Paste and Find…
- **Links.** ⌘-click on an http or https URL opens it in the default browser,
  even while the program reports the mouse. While ⌘ is held over a link it is
  underlined and the pointer is a hand.
- **Images.** A click on an image under a prompt grows it over its pane; a click
  or Esc puts it back, and neither reaches the program.
- **The wheel** goes to a program that reports the mouse, sends arrow keys on
  the alternate screen, and otherwise scrolls ply's own view of the scrollback.
  Lines that images pushed out at the top come back first.
- **Dropped files** are typed into the pane they land on as escaped paths, and
  that pane takes focus.

`docs/terminal.md` describes selection, copy, paste, search and links.

## What goes to the pty

Everything that is not a ⌘ chord, but for the Esc that puts a grown image back: Esc, Tab, ⇧Tab, Enter, every Ctrl chord,
every ⌥ chord, bare letters and digits, function keys, arrows. Presses and
repeats are sent as KEY frames and plyd encodes them against the pane's modes
(`keys.rs`, `docs/terminal.md`). A key typed into a scrolled-back pane returns
it to the live screen. Two rules on the way:

- **⇧⏎ inserts a newline.** plyd sends LF (`0x0A`, the same as Ctrl+J, which
  both CLIs read as "insert newline") unless the pane enabled the kitty keyboard
  protocol, in which case the encoder's own report goes out.
- **The CLIs' dialogs are answered in the pane** like any key: their option
  lists differ by CLI, version and permission mode, so ply never picks an option
  by its number. ⌘Y and ⌘. send a meaning instead (`pane.answer`, Ruling R55).

**⌥ types the layout's character.** The app sends the character ⌥ produced and
marks ⌥ as consumed when it changed the key's character, so layouts that type
`@ [ ] { } | ~` with ⌥ (German, Nordic and others) keep working: German ⌥L
sends `@`. plyd's encoder applies `option_as_meta` (`docs/configuration.md`);
the app has no control for it.

## The find bar

⌘F opens it in the focused pane; it takes the keys without ⌘ until it closes,
and nothing typed there reaches the pty. ⌘ chords keep working.

| Keys | What it does |
|---|---|
| typing, ⌫ (⌥⌫ a word), ⌦, ←→ | edit the query; each searches again and jumps to the newest match |
| ↑ or ⏎ | the next older match |
| ↓ | the next newer match |
| esc | closes the bar |

## The answer card

When a pane that is not in view asks something, a card under the bar shows it:
the pane's address, how long it has waited, and the question as it stands on
that pane's screen. It keeps to one question until that is settled, then shows
the next; "1 of N" counts them. It comes up once you have stayed on one screen
for 0.2 s, and never over the form, the overview or a focused pane that asks.

| Keys | What it does |
|---|---|
| ⌘Y | Yes. Only for a permission dialog whose first option allows this once and nothing more ("Yes", "Yes, proceed", "Yes, just this once" and Codex's yes for one turn). For any other the card has no Yes and ⌘Y only says so. |
| ⌘. | No. Only for a permission dialog. |
| ⌘J | Goes to the pane. |

Neither key answers a question that has stood for less than 0.4 s or that is no
longer the one on the pane's screen, so a key pressed twice, or as the question
changes, answers nothing. The card's `^` folds it away; ⌘J still finds the pane, and its
next question shows again. A dialog ply cannot read shows without its text, and
only ⌘J opens it.

## The overview

⌘E shows every pane in its place under its folder's name: the state in words over
a picture of its screen. Opening it resizes no pane, and nothing typed there reaches one.

| Keys | What it does |
|---|---|
| 1 – 9, with or without ⌘ | the folder, and within 1.1 s a second digit for its pane; one digit alone goes to the folder |
| ⌘J | the next pane that needs you |
| ⌘N, ⌘T | the new-pane form |
| ⌘E, esc | back to where you were |

A click on a pane goes to it.

## The new-pane form

It takes the place the pane will have and names its address. The panes beside it
keep their size, showing their newest lines, until the new one starts, so opening and
cancelling it redraws nothing. Going elsewhere by a click leaves the form, and what was
typed is there again the next time.

| Keys | What it does |
|---|---|
| typing | the first prompt |
| ⏎, ⌘⏎ | starts the pane |
| ⇧⏎, ⌥⏎ | begins a line in the prompt |
| ⇥, ⌘N | the next agent: Claude Code, Codex, Shell |
| ⌘1 – ⌘9 | picks a folder: the bar's own, with the digits they have there, then recent ones |
| ⌘Z | undoes typing |
| esc | cancels, and returns to the screen ⌘N was pressed on |

"Other folder…" opens a search instead: ↑↓ move, wrapping, ⏎ takes the
highlighted folder, esc goes back to the offered ones, and Browse… opens the macOS folder
picker. "Own worktree", for Claude Code, runs `claude --worktree`: named as typed
beside it, else after the prompt's first words, else after the time.

The account menu (⌘⇧A) is a menu: ↑↓ move, typing selects by name, ⏎ runs the
item and esc closes it.

**The search** (Ruling R57). Its list shows at most eight
folders, each as a `~`-abbreviated path with the folder's own name emphasised
and a tag: `recent` for a folder a pane of this workspace used (its open panes
first, then its stored sessions, most recent first, only folders that still
exist, at most 50), `repo` for a git repository the background scan of the home
directory found (`docs/configuration.md` has its bounds), none for a
completion. An empty field lists the recent folders. Anything else matches the
segment after the last `/` against the folder's name, else the whole query
against the `~`-abbreviated path, case-insensitively: an exact match ranks above
a prefix, a prefix above a contiguous run and that above scattered letters; a
match in the name ranks above one in the path; a recent folder counts one step
more; and ties go to recents, then repositories, then completions, then by
recency and the shorter path. Text starting with `/`, `~` or `.` also completes:
the sub-folders of the deepest existing folder it names, matched by the segment
typed after it (hidden ones once that segment starts with `.`; a relative path
starts from the folder the form opened in). Taking a suggestion writes the
folder's path with `~` for the home directory. Browse… opens the macOS folder picker and writes the chosen folder the
same way.

The form starts on the focused pane's folder, else the workspace's, else the
home directory, and on Codex when the focused pane runs it, else on Claude Code. Starting sends
`pane.create` and focuses the new pane; plyd's error is shown in the form.
