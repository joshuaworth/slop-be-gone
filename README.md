<div align="center">

<img src="docs/icon.png" width="150" alt="The Slop Be Gone icon: green goo on a pane of glass with one clean stripe wiped through it">

# 🧽 Slop Be Gone

### Your AI agents leave slop on your Mac. One press and it's gone.

<img src="docs/hero.webp" width="880" alt="A window covered in dripping goo over a giant number. A squeegee flies to the top and wipes the whole pane clean.">

**Free. Open source. No account. No tracking. No network code at all.**

</div>

---

Coding agents are fast, and they are messy. Every build, every install, every extra checkout stays on
your disk long after the agent has moved on.

Slop Be Gone finds it, shows it to you as **goo running down a pane of glass**, and hands you a squeegee.
The more slop you have, the lower it hangs. The squeegee is the button. It moves as the files really go.

And it is **paranoid** about your work. Nearly everything it offers comes back with a build, an install
or a download, and the table below says so where it does not. If it is not sure about something, it leaves it alone.

---

## ⚡ Quick Facts

| | |
|---|---|
| **What it is** | A Mac app, a menu bar icon and a command line tool |
| **Needs** | macOS 14 or newer |
| **Built with** | Swift, SwiftUI and one Metal shader. No third-party code |
| **Price** | Free, MIT license |
| **Status** | 🟢 Version 0.1, build it yourself. A ready-made download is planned |

---

## 🫧 What It Clears

| Slop | What it really is | How it comes back |
|---|---|---|
| 🟢 **Build leftovers** | `build`, `dist`, `.next`, `target`, `.build`, DerivedData | Your next build makes it again |
| 🟠 **Old package installs** | `node_modules` in projects idle for 60 days | One install |
| 🟡 **Download caches** | Copies that package managers keep around | Downloaded again when needed |
| 🔵 **Stock simulators** | Default simulators not used in 30 days, reset to new | A fresh device. Apps and data in it are gone |
| 🟣 **Abandoned checkouts** | Extra git worktrees, clean and idle for 3 days | The branch and its commits stay |
| 🩷 **Old crash symbols** | Symbols for older builds, if the project is set to upload them | They do not. The newest 3 builds keep theirs |

---

## 🛡️ What It Refuses To Touch

This is the part we care about most. **When a check cannot get an answer, the item stays.**

| It stays if... | Why |
|---|---|
| 🤖 **An agent is working there** | It knows ten or so agents by name, and follows the shells and builds they start |
| ✏️ **The project changed in the last hour** | That catches the agents it does not know |
| 🏃 **Any program is running there** | A server, a helper, a terminal left open, or a startup item that is off right now. The terminal you run the command from does not count |
| 🔨 **A build is running** | Shared caches wait until it finishes |
| ⏱️ **Anything inside changed in the last hour** | Something may still be using it |
| 📌 **Git tracks it** | Then it is part of your project |
| 🙋 **Git does not mark it as disposable** | It could be yours. With no git at all, `build` and `dist` always stay |
| 📦 **A build folder holds something that looks shipped** | App packages, installers, crash symbols. A rebuild cannot give you the exact one back |
| 🔑 **A build folder holds a key, a certificate or a `.env`** | Nobody wants to have that day |
| 🪆 **It holds another git repo** | Somebody's work could be in there |
| ✍️ **A checkout has work that is not committed** | Same goes for commits on no branch, a merge in progress, and local files like `.env` |
| 🪤 **A checkout's repo runs its own programs through git** | Looking at a stranger's code must never run it |
| 📱 **A simulator was renamed or used lately** | It may hold a test account |
| 🔒 **It is in a protected place** | Keys, photos, music, movies, iCloud Drive, Xcode archives, agent chat history |
| 🙈 **It cannot see what is running** | Then nothing goes at all |

Everything is **checked again right before it goes**, because an agent can start work between the look and
the press. Then you get a receipt.

Known packages inside those folders are the exception: they ship sample keys and their own repos, and an install
brings them back.

> ⚠️ What goes does not pass through the Trash. Read the receipt first: click **What goes, what stays**.

<div align="center">
<img src="docs/receipt.png" width="49%" alt="A paper receipt listing what goes and what stays, with a reason for each">
<img src="docs/night.png" width="49%" alt="The same window at night, with the goo glowing">
</div>

---

## 🚀 Get It

You need Xcode 26 or newer. We build it with Xcode 27.1.

```bash
git clone https://github.com/joshuaworth/slop-be-gone.git
cd slop-be-gone
brew install xcodegen
scripts/build.sh
```

The last line prints where the app is. Drag it to Applications.

### ⌨️ Only want the terminal?

```bash
swift run slopbegone scan          # looks, removes nothing
swift run slopbegone clear --yes   # clears what passed every check
```

| Option | What it does |
|---|---|
| `--root DIR` | Look only in this folder, and skip shared caches and simulators. Repeat it for more folders |
| `--no-global` | Skip shared caches and simulators |
| `--json` | Print the scan as JSON |

### 👀 Just want to see the goo?

Demo mode uses made-up files. It never reads or removes anything of yours.

```bash
open -n ".build/xcode/Build/Products/Release/Slop Be Gone.app" --args --demo heavy
```

---

## 🧠 How It Works

| Step | Where |
|---|---|
| 🔍 **Find** folders with telltale names | [`Scanner.swift`](Sources/SlopEngine/Scanner.swift) |
| 👁️ **See** which agents and builds are running, and where | [`Probe.swift`](Sources/SlopEngine/Probe.swift) |
| ⚖️ **Judge** every item against the safety rules | [`Rules.swift`](Sources/SlopEngine/Rules.swift) |
| 🔦 **Look through** everything inside it | [`Tree.swift`](Sources/SlopEngine/Tree.swift) |
| 🧹 **Judge again**, then remove, then write the receipt | [`Clearer.swift`](Sources/SlopEngine/Clearer.swift) |
| 🫠 **Pour, drip and wipe** the goo | [`GooSim.swift`](App/Sources/GooSim.swift), [`Shaders.metal`](App/Sources/Shaders.metal) |

No AI decides what gets deleted. The rules are ordinary code you can read in one sitting, backed by
[60 tests](Tests/SlopEngineTests) that set traps for them on throwaway git repos.

```
Sources/SlopEngine   the engine: find, judge, clear
Sources/slopbegone   the command line tool
Tests                the safety rules, tested on throwaway git repos
App                  the Mac app: the glass, the goo, the squeegee, the receipt
scripts              build the app, draw the icon, take pictures
```

---

## 🤝 Help Out

Found something it should never have offered to clear? **That is the most important bug you can report.**
See [CONTRIBUTING.md](CONTRIBUTING.md) and [SECURITY.md](SECURITY.md).

If it gave you some disk back, a ⭐ helps other people find it.

---

## 📄 License

The code is [MIT](LICENSE). Use it, change it, ship it. The Slop Be Gone name and icon belong to Intent Mesh LLC,
so please give your own version its own name and icon. The typeface is Bagel Fat One, under the
[SIL Open Font License](App/Sources/Fonts/BagelFatOne-OFL.txt).

Made by [Intent Mesh](https://intentmesh.dev). Questions: support@intentmesh.dev
