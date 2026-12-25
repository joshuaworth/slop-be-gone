# 🤝 Contributing

Thank you for helping. A few things keep this app safe to run on a stranger's Mac.

| Rule | Why |
|---|---|
| **When in doubt, keep it** | If a check cannot get an answer, the item stays |
| **A new kind of slop needs proof** | Show what makes it, and how it comes back |
| **A new safety rule comes with a test** | Write the trap first, then the rule that avoids it |
| **Nothing goes online** | No network code, no analytics |

## 🧪 Before you open a pull request

```bash
swift test
```

The tests build throwaway git repos in a temporary folder. They never touch your projects.

Changed how the app looks? Add a picture from demo mode:

```bash
scripts/build.sh Debug
scripts/shot.sh /tmp/shots clear "--demo heavy --auto-clear 2" 1 4 6
```

## 🐛 Reporting a bug

Please take out folder names you would rather keep private before you paste a receipt or a scan.
